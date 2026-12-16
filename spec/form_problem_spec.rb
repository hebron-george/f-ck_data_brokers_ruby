# frozen_string_literal: true

# A person can report an unusable form without submitting it or giving a broker new information.
RSpec.describe 'a form problem' do
  it 'queues one answer when details are declined, and can be undone' do
    request = sent_request
    ref, original = request['ref'], request['body']
    sent, due = request['sent_at'], request['due_at']
    FDB::Replies.read_reply(state, ref, 'Please submit your request through our privacy portal.')
    page = '<form><label>Phone<input class="required" name="phone"></label></form>'
    allow(FDB::FormCheck).to receive(:read_page).and_return(page)
    check = FDB::FormCheck.form_check(state, ref)
    expect(check['meaning']).to include('formproblem ' + ref + ' details')
    expect(FDB::Records.form_waiting(request)).to be_truthy
    expect(FDB::Records.unsent(state)).to be_empty
    forms = FDB::Pages.write_forms_page(state)
    FDB::Storage.save(state)
    expect(FDB::Outbound).not_to receive(:smtp_send)
    out = output_of { expect(FDB::CLI.main(['formproblem', ref, 'details'])).to eq(0) }
    expect(out).to include('send.html')
    expect(File.read(forms, encoding: 'UTF-8')).not_to include(ref)
    loaded = FDB::Storage.load
    request = loaded['requests'][ref]
    expect(FDB::Tracker.listing(loaded)['rows'][0]['state']).to eq('form follow-up written, not sent')
    unsent = FDB::Records.unsent(loaded)
    expect(unsent.size).to eq(1)
    item = unsent[0]
    expect(item['to']).to eq(loaded['brokers'][request['broker']]['email'])
    expect(item['body']).to include('additional personal information')
    expect(item['body']).not_to include('Sampleville')
    expect(item['body']).not_to include('avery@example.com')
    expect([request['sent_at'], request['due_at']]).to eq([sent, due])
    expect { FDB::Tracker.form_problem(loaded, ref, 'details') }.to raise_error(FDB::Errors::Oops)
    FDB::Roster.skip_brokers(loaded, ref)
    expect(FDB::Records.form_waiting(request)).to be_truthy
    expect(request['answers']).to eq([])
    FDB::Tracker.form_problem(loaded, ref, 'details')
    FDB::Tracker.mark_sent(loaded, [ref])
    expect([request['state'], request['sent_at'], request['due_at']]).to eq(['answered', sent, due])
    expect(request).not_to have_key('via')
    expect(request['body']).to eq(original)
    expect { FDB::Tracker.form_problem(loaded, ref, 'details') }.to raise_error(FDB::Errors::Oops)
  end

  it 'never lets a broken link leave the reply, and a later outcome cancels the draft' do
    request = sent_request
    ref = request['ref']
    allow(FDB::FormCheck).to receive(:read_page).and_raise(RuntimeError, 'no page is read')
    result = FDB::Replies.read_reply(state, ref, 'Click the link to verify your email https://broker1.example.com/check?token=private')
    expect(result['meaning']).to include('formproblem ' + ref + ' broken')
    expect(FDB::Records.unsent(state)).to be_empty
    FDB::Storage.save(state)
    result = FDB::MCPServer.call_tool('fdb_form_problem', { 'ref' => ref, 'reason' => 'broken' })
    expect(File.exist?(result['send_page'])).to be(true)
    expect(result['answer']['body']).to include('working link')
    expect(result['answer']['body']).not_to include('token=')
    loaded = FDB::Storage.load
    expect(FDB::Replies.read_reply(loaded, ref, "Your information has been deleted.\n\n" + result['answer']['body'])['kind']).to eq('done')
    expect(loaded['requests'][ref]['state']).to eq('done')
    expect(FDB::Records.unsent(loaded)).to be_empty
    expect { FDB::Tracker.form_problem(loaded, ref, 'broken') }.to raise_error(FDB::Errors::Oops)
  end

  it 'pauses and resumes an unreachable form-only broker' do
    person
    state['brokers']['me-form'] = { 'name' => 'Only Forms', 'email' => '', 'website' => 'https://form.example.com' }
    sheet = FDB::Tracker.prepare_forms(state)[0]
    ref = sheet['ref']
    allow(FDB::FormCheck).to receive(:read_page).and_raise(SocketError, 'offline')
    expect { FDB::FormCheck.form_check(state, ref) }.to raise_error(FDB::Errors::Oops, /formproblem #{ref} broken/)
    expect(FDB::Records.form_waiting(sheet)).to be_truthy
    result = FDB::Tracker.form_problem(state, ref, 'broken')
    expect(result['meaning']).to include('on hold')
    expect(result['answer']).to be_nil
    expect(FDB::Records.form_waiting(sheet)).to be_falsey
    expect(FDB::Tracker.prepare_forms(state)).to be_empty
    expect(FDB::Tracker.mark_sent(state, [ref])).to be_empty
    expect(FDB::Records.unsent(state)).to be_empty
    expect([sheet['sent_at'], sheet['due_at']]).to eq([0, 0])
    expect(FDB::Tracker.chase(state)).to eq({ 'complaints' => [], 'reminders' => [] })
    state['profile']['name'] = 'Avery Newname'
    FDB::Tracker.redraft(state)
    FDB::Tracker.form_problem(state, ref, 'retry')
    expect(FDB::Records.form_waiting(sheet)).to be_truthy
    expect(sheet['body']).to include('Avery Newname')
    expect(FDB::Tracker.mark_sent(state, [ref])).to eq([ref])
  end

  it 'never retries a dead address after a bounce' do
    request = sent_request
    ref = request['ref']
    expect(FDB::Replies.read_reply(state, ref, 'Delivery Status Notification (Failure). User unknown.')['kind']).to eq('bounced')
    expect(FDB::Records.form_waiting(request)).to be_truthy
    expect(FDB::Tracker.form_problem(state, ref, 'broken')['answer']).to be_nil
    expect(FDB::Records.unsent(state)).to be_empty
  end

  it 'sends only the new follow-up for an overdue request' do
    request = sent_request
    ref = request['ref']
    request['due_at'] = FDB::Clock.now - 1
    FDB::Tracker.chase(state)
    expect(request['reminded']).to be_truthy
    FDB::Tracker.form_problem(state, ref, 'broken')
    expect(request).not_to have_key('reminded')
    expect(FDB::Tracker.chase(state)['reminders']).to be_empty
    seen = mail_server
    ENV['FDB_SMTP_HOST'] = 'smtp.example.com'
    FDB::Tracker.send_all(state, 20, 'app-password-for-test')
    expect(seen['messages'].size).to eq(1)
    message = seen['messages'][0]
    expect(message['Subject']).to include(ref)
    expect(message.content).to include('working link')
    expect(request['state']).to eq('answered')
  end

  it 'returns an earlier form redirect to email only after sending' do
    request = sent_request
    ref = request['ref']
    request.merge!('state' => 'form', 'via' => 'form', 'body' => 'Older form text')
    FDB::Tracker.form_problem(state, ref, 'broken')
    FDB::Tracker.mark_sent(state, [ref])
    expect(request).not_to have_key('via')
    FDB::Replies.read_reply(state, ref, 'Your data has been blocked from future sharing.')
    expect(request['state']).to eq('suppressed')
    expect(FDB::Tracker.waiting_for_reply(request)).to be(true)
    FDB::Replies.read_reply(state, ref, 'We have deleted your data.')
    expect(request['state']).to eq('done')
  end

  it 'never writes a follow-up for bad input, unsent mail or skipped brokers' do
    request = sent_request
    ref = request['ref']
    draft = FDB::Tracker.prepare(state, 1, 'broker 2')[0]
    [['req-unknown', 'broken'], [draft['ref'], 'broken'], [ref, 'retry'], [ref, 'other']].each do |key, reason|
      expect { FDB::Tracker.form_problem(state, key, reason) }.to raise_error(FDB::Errors::Oops)
    end
    FDB::Roster.skip_brokers(state, state['brokers'][request['broker']]['name'])
    expect { FDB::Tracker.form_problem(state, ref, 'details') }.to raise_error(FDB::Errors::Oops)
    expect(request['state']).to eq('sent')
    expect(FDB::Records.unsent(state).map { |item| item['ref'] }).to eq([draft['ref']])
  end
end
