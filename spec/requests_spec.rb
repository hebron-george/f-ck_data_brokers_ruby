# frozen_string_literal: true

require 'tmpdir'

# Each request from draft to done: writing, forms, chasing, the routine and where things stand.
RSpec.describe 'requests' do
  def labels
    state.fetch('mail', []).map { |m| m['label'] }
  end

  def refs_of(items)
    items.map { |item| item['ref'] }
  end

  it 'writes letters once per broker and keeps to the limit' do
    person
    expect(FDB::Tracker.prepare(state, 5).size).to eq(5)
    expect(FDB::Tracker.prepare(state, 100).size).to eq(25)
    expect(FDB::Tracker.prepare(state, 100)).to eq([]), 'nobody is written to twice'
    refs = state['requests'].keys
    expect(FDB::Tracker.mark_sent(state, refs).size).to eq(30)
    expect(FDB::Tracker.mark_sent(state, refs)).to eq([]), 'sent once'
    request = state['requests'][refs[0]]
    expect(request['due_at'] - request['sent_at']).to eq(45 * FDB::Clock::DAY)
  end

  it 'keeps form sheets to the brokers the person names' do
    person
    [['form-a', 'Alpha Forms Inc'], ['form-b', 'Beta Lookup LLC'], ['form-c', 'Gamma Forms Ltd']].each do |key, name|
      state['brokers'][key] = { 'name' => name, 'email' => '', 'website' => 'https://' + key + '.example.com' }
    end
    expect(FDB::Tracker.prepare_forms(state, 10, 'beta').map { |r| state['brokers'][r['broker']]['name'] }).to eq(['Beta Lookup LLC'])
    FDB::Storage.save(state)
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call', 'params' => { 'name' => 'fdb_forms', 'arguments' => { 'match' => 'gamma' } } })['result']
    expect(result['isError']).to be(false)
    named = JSON.parse(result['content'][0]['text'])['forms'].map { |form| form['broker'] }
    expect(named.sort).to eq(['Beta Lookup LLC', 'Gamma Forms Ltd']), 'over MCP too, only the named broker gets a new sheet; the earlier one is still waiting'
  end

  it 'answers an ID demand once, then sends a final notice, then points to the regulator' do
    ref = sent_request('california')['ref']
    first = FDB::Replies.read_reply(state, ref, "Please send a copy of your driver's license.")
    expect(first['kind']).to eq('wants_id')
    expect(first['answer']['body']).to include('I do not agree to send one')
    expect(first['answer']['body']).to include('11 CCR section 7026')
    expect(first['answer']['to']).to eq('privacy@broker1.example.com')
    FDB::Tracker.mark_sent(state, [ref]) # an answer counts once it has gone out
    second = FDB::Replies.read_reply(state, ref, 'We still require your photo ID.')
    expect(second['answer']['kind']).to eq('final_notice')
    expect(second['answer']['body']).to include('I will file a complaint about this refusal with the California Privacy Protection Agency')
    FDB::Tracker.mark_sent(state, [ref]) # the final notice went out too
    expect(FDB::Replies.read_reply(state, ref, 'We still require your photo ID.')['answer']).to be_nil, 'the notice is never repeated'
    expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'not before the notice period ends'
    state['requests'][ref]['notice_due'] = FDB::Clock.now - 1
    complaint = FDB::Tracker.chase(state)['complaints'][0]
    expect(complaint['regulator']).to eq('the California Privacy Protection Agency')
    expect(complaint['how']).to include('https://cppa.ca.gov/webapplications/complaint')
  end

  it 'puts a broker that insists on its form on the forms page for the person to fill' do
    request = sent_request
    result = FDB::Replies.read_reply(state, request['ref'], 'Please submit your request through our privacy portal.')
    expect(result['form']).to eq('https://broker1.example.com/privacy')
    expect(result['answer']).to be_nil
    expect(state['requests'][request['ref']]['state']).to eq('form')
    page = Pathname(FDB::Pages.write_forms_page(state)).read
    ['href="https://broker1.example.com/privacy"', 'data-copy="Avery Exampleton"', 'data-copy="Sampleville">Copy locality', 'data-copy="CA">Copy region',
     'data-copy="USA">Copy country or territory', 'do their CAPTCHA'].each { |part| expect(page).to include(part) }
    expect(FDB::Tracker.mark_sent(state, [request['ref']])).to eq([request['ref']])
    expect(state['requests'][request['ref']]['state']).to eq('sent')
    # A form address that is not a plain web address is never offered.
    expect(FDB::Addresses.form_url({ 'rights_url' => 'javascript:alert(1)' })).to eq('')
    expect(FDB::Addresses.form_url({ 'rights_url' => 'https://x.example.com/a b' })).to eq('')
    # Brokers often register the address without https:// in front; that is still their page.
    expect(FDB::Addresses.form_url({ 'rights_url' => 'www.example.com' })).to eq('https://www.example.com')
    expect(FDB::Addresses.form_url({ 'rights_url' => 'example.com/privacy;' })).to eq('https://example.com/privacy')
    expect(FDB::Addresses.form_url({ 'rights_url' => 'call us', 'website' => 'https://example.com' })).to eq('https://example.com')
    expect(FDB::Addresses.form_url({ 'rights_url' => 'call us on the phone', 'website' => '' })).to eq('')
  end

  it 'closes the request on done and no record, and gives quiet brokers one reminder' do
    person
    a, b, c = FDB::Tracker.prepare(state, 3)
    FDB::Tracker.mark_sent(state, [a['ref'], b['ref'], c['ref']])
    FDB::Replies.read_reply(state, a['ref'], 'Your information has been deleted.')
    FDB::Replies.read_reply(state, b['ref'], 'We could not find any records matching your details.')
    expect([a['state'], b['state']]).to eq(%w[done no_record])
    expect(FDB::Tracker.chase(state)['reminders']).to eq([])
    c['due_at'] = FDB::Clock.now - 1
    reminders = FDB::Tracker.chase(state)['reminders']
    expect(refs_of(reminders)).to eq([c['ref']])
    expect(reminders[0]['body']).to match(/That was \d+ days ago and I have no answer/)
    expect(FDB::Tracker.chase(state)['reminders']).to eq([]), 'one reminder, not a campaign'
  end

  it 'keeps answers, reminders and notices on the send page, and sends them with send' do
    ref = sent_request('california')['ref']
    FDB::Replies.read_reply(state, ref, 'Please send a copy of your passport.')
    expect(labels).to eq(['answer-wants_id'])
    page = Pathname(FDB::Pages.write_send_page(state)).read
    expect(page).to include('answer wants id')
    expect(page).to include('I do not agree to send one')
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@gmail.com', 'Sampleville', 'CA', 'USA', 'california')
    seen = mail_server
    expect(FDB::Tracker.send_all(state, 20, 'x')).to eq([ref + ' (answer-wants_id)'])
    expect(state['mail']).to eq([])
    expect(seen['messages'][0]['Subject']).to start_with('Re: ')
    # Marking a request as sent by hand clears its follow-ups too.
    FDB::Replies.read_reply(state, ref, 'We still need your passport.')
    expect(labels).to eq(['final-notice'])
    FDB::Tracker.mark_sent(state, [ref])
    expect(state['mail']).to eq([])
  end

  it 'takes back, on what they say next, what was written to them and not yet sent' do # issues 49 and 50
    ref = sent_request('california')['ref']
    request = state['requests'][ref]
    # The same excuse twice, read before anything went out (an automatic reply, then a person): one answer, no final notice.
    FDB::Replies.read_reply(state, ref, 'We need additional information to process your request.')
    again = FDB::Replies.read_reply(state, ref, 'We need additional information to process your request.')
    expect(again['answer']['kind']).to eq('wants_details')
    expect([labels, request['answers']]).to eq([['answer-wants_details'], ['wants_details']])
    # Then they say it is done: the answer to their excuse never goes out, and nothing says it did.
    FDB::Replies.read_reply(state, ref, 'Your information has been deleted.')
    expect([state['mail'], request['answers'], request['state']]).to eq([[], [], 'done'])
    expect(FDB::Records.unsent(state)).to eq([]), 'send has nothing to mail them'
    expect(request['log'].join(' ')).not_to include('Answer wants details sent.')
  end

  it 'sets aside unsent mail on skip with a reference, without calling it sent' do # issue 49
    ref = sent_request('california')['ref']
    request = state['requests'][ref]
    FDB::Replies.read_reply(state, ref, 'Please send a copy of your passport.')
    FDB::Tracker.mark_sent(state, [ref]) # the person sent that answer themselves
    FDB::Replies.read_reply(state, ref, 'We still need your passport.')
    expect(labels).to eq(['final-notice'])
    expect(FDB::Roster.skip_brokers(state, ref)['set_aside']).to eq([ref + ' (final-notice)'])
    expect([state['mail'], request['answers'], request.key?('notice_due')]).to eq([[], ['wants_id'], false])
    expect(request['log'].join(' ')).not_to include('Final notice sent.')
    request['due_at'] = FDB::Clock.now - 30 * FDB::Clock::DAY
    expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'nobody ignored a notice they never got'
    expect(state.fetch('skip', [])).to eq([]), 'only the mail is set aside, not the broker'
    # Skipping a broker by name also throws away an answer still waiting for it.
    FDB::Replies.read_reply(state, ref, 'Your request has been denied.')
    expect(state['mail']).not_to be_empty
    FDB::Roster.skip_brokers(state, state['brokers'][request['broker']]['name'])
    expect(state['mail']).to eq([])
    expect(FDB::Tracker.chase(state)).to eq({ 'reminders' => [], 'complaints' => [] }), 'nor reminded, though it is late'
    FDB::Storage.save(state)
    expect(output_of { expect(FDB::CLI.main(['skip', ref])).to eq(0) }).to include('nothing was waiting')
  end

  it 'leaves a broker out on skip with the reference of its unsent first letter' do # issue 64
    person
    FDB::Storage.save(state)
    alpha = beta = nil
    said = output_of do
      expect(FDB::CLI.main(%w[letters --limit 2])).to eq(0)
      alpha, beta = FDB::Storage.load['requests'].values
      expect(FDB::CLI.main(['skip', alpha['ref']])).to eq(0) # what the send page says to do to leave one out
      expect(FDB::CLI.main(%w[sent all])).to eq(0)
    end
    saved = FDB::Storage.load
    name = saved['brokers'][alpha['broker']]['name']
    expect(said).to include('Skipping 1 brokers: ' + name)
    expect([saved['requests'].key?(alpha['ref']), saved['skip']]).to eq([false, [alpha['broker']]]), 'thrown away, as when skipped by name'
    expect(home.join('outbox', 'send.html').read).not_to include(name)
    expect(said.split('Marked as sent:')[1].split).to eq([beta['ref']])
    expect(FDB::Tracker.prepare(saved, 100).map { |r| r['broker'] }).not_to include(alpha['broker']), 'and never written again'
  end

  it 'takes on sent and skip only the email named when several share a reference' do # issue 67
    ref = sent_request('california')['ref']
    request = state['requests'][ref]
    FDB::Replies.read_reply(state, ref, 'Please send a copy of your passport.')
    request['due_at'] = FDB::Clock.now - 1
    FDB::Tracker.chase(state) # the deadline passed while the answer still waits: two emails under one reference
    expect(labels).to eq(%w[answer-wants_id reminder])
    page = Pathname(FDB::Pages.write_send_page(state)).read
    expect(page.include?(ref + ':answer-wants_id') && page.include?(ref + ':reminder')).to be(true), 'each card shows what to type for it'
    FDB::Storage.save(state)
    shown = output_of do
      expect(FDB::CLI.main(['sent', ref])).to eq(1)
      expect(FDB::CLI.main(['skip', ref])).to eq(1)
    end
    expect(shown).to include('sent ' + ref + ':answer-wants_id'), 'it says how to name the one that went'
    expect(shown).to include('skip ' + ref + ':answer-wants_id')
    saved = FDB::Storage.load
    expect(saved['mail'].size).to eq(2), 'nothing is recorded or set aside when it is not clear which one'
    aside = JSON.parse(JSON.generate(saved))
    expect(FDB::Roster.skip_brokers(aside, ref + ':reminder')['set_aside']).to eq([ref + ' (reminder)'])
    expect(aside['mail'].map { |m| m['label'] }).to eq(['answer-wants_id']), 'leaving out the reminder keeps the answer'
    expect(FDB::Tracker.record_sent(saved, [ref + ':answer-wants_id'])).to eq([ref + ' (answer-wants_id)'])
    expect(saved['mail'].map { |m| m['label'] }).to eq(['reminder']), 'the reminder still waits on the send page'
    expect(FDB::Tracker.record_sent(saved, [ref])).to eq([ref + ' (reminder)']), 'with one left, the reference alone is enough'
    log = saved['requests'][ref]['log'].join(' ')
    expect([log.scan('Answer wants id sent.').size, log.scan('Reminder sent.').size]).to eq([1, 1])
  end

  it 'tells in status an answer written from an answer sent' do # issue 65
    ref = sent_request('california')['ref']
    FDB::Replies.read_reply(state, ref, 'Please send a copy of your passport.')
    expect(FDB::Tracker.status(state)['by_state']).to eq({ 'answer written, not sent' => 1 })
    FDB::Tracker.mark_sent(state, [ref]) # the person sent it and said so
    expect(FDB::Tracker.status(state)['by_state']).to eq({ 'you answered their excuse' => 1 })
  end

  it 'tells in find a letter waiting to go from one sent' do # issue 66
    person
    status = ->(name) { FDB::Roster.find_brokers(state, name)['brokers'][0]['status'] }
    letter = FDB::Tracker.prepare(state, 1)[0]
    sheet = FDB::Tracker.prepare(state, 1, 'Example Broker 2')[0]
    sheet['via'] = 'form' # the same request as a form sheet, for a broker with only a form
    first, second = [letter, sheet].map { |r| state['brokers'][r['broker']]['name'] }
    expect([status.call(first), status.call(second)]).to eq(['letter written, not sent', 'form sheet written, not submitted'])
    FDB::Tracker.mark_sent(state, [letter['ref'], sheet['ref']])
    expect([status.call(first), status.call(second)]).to eq(['already asked', 'already asked'])
  end

  it 'can report a broker that never answers a reminder too' do
    request = sent_request('canada_other')
    request['due_at'] = FDB::Clock.now - 1
    expect(FDB::Tracker.chase(state)['reminders'].size).to eq(1)
    expect(labels).to eq(['reminder'])
    expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'not straight after the reminder'
    request['reminded'] = FDB::Clock.now - 15 * FDB::Clock::DAY
    expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'a reminder still waiting to go has not been ignored (issue 113)'
    FDB::Tracker.mark_sent(state, [request['ref']]) # the reminder went
    expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'its days start when it goes'
    request['reminded'] = FDB::Clock.now - 15 * FDB::Clock::DAY
    complaint = FDB::Tracker.chase(state)['complaints'][0]
    expect(complaint['why']).to eq('never answered, even after a reminder')
    expect(complaint['regulator']).to eq('the Office of the Privacy Commissioner of Canada')
    # With no law behind the request there is nobody to report to.
    other = { 'profile' => nil, 'brokers' => {}, 'requests' => {} }
    FDB::Person.set_profile(other, 'Avery Exampleton', 'avery@example.com', '', '', '', 'other')
    FDB::Roster.add_broker(other, 'Example Broker', 'privacy@broker.example.com')
    quiet = FDB::Tracker.prepare(other)[0]
    FDB::Tracker.mark_sent(other, [quiet['ref']])
    quiet.update('due_at' => FDB::Clock.now - 40 * FDB::Clock::DAY, 'reminded' => FDB::Clock.now - 30 * FDB::Clock::DAY)
    expect(FDB::Tracker.chase(other)['complaints']).to eq([])
  end

  # "We received your request" is not a deletion: when the deadline passes with nothing more, the broker is asked to
  # confirm what it did, once, and a broker that stays quiet after that is reported like a silent one.
  it 'reminds once a broker that only said received, and can report it too' do
    request = sent_request('canada_other')
    expect(FDB::Replies.read_reply(state, request['ref'], 'Thank you. We have received your request.')['kind']).to eq('received')
    expect(request['state']).to eq('acknowledged')
    expect(FDB::Tracker.chase(state)['reminders']).to eq([]), 'not before the deadline'
    request['due_at'] = FDB::Clock.now - 1
    reminders = FDB::Tracker.chase(state)['reminders']
    expect(refs_of(reminders)).to eq([request['ref']])
    expect(reminders[0]['body']).to match(/That was \d+ days ago, and you have not confirmed that it was carried out\./)
    expect(FDB::Tracker.chase(state)['reminders']).to eq([]), 'one reminder, not a campaign'
    FDB::Tracker.mark_sent(state, [request['ref']]) # the reminder went
    expect(request['state']).to eq('acknowledged'), 'they still said "received" and nothing more'
    expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'not straight after the reminder'
    request['reminded'] = FDB::Clock.now - 15 * FDB::Clock::DAY
    complaint = FDB::Tracker.chase(state)['complaints'][0]
    expect(complaint['why']).to eq('did not carry it out, even after a reminder')
    expect(complaint['regulator']).to eq('the Office of the Privacy Commissioner of Canada')
  end

  # Issue 113: a complaint must never describe a notice the broker never got.
  it 'counts a reminder or final notice from when it goes, not when it is written' do
    request = sent_request('california')
    start = FDB::Clock.now
    ref = request['ref']
    at = lambda do |days, &block|
      allow(FDB::Clock).to receive(:now).and_return(start + days * FDB::Clock::DAY)
      block.call
    ensure
      allow(FDB::Clock).to receive(:now).and_call_original
    end
    FDB::Replies.read_reply(state, ref, "Please send a copy of your driver's license.")
    FDB::Tracker.mark_sent(state, [ref])
    FDB::Replies.read_reply(state, ref, 'We still require your photo ID.')
    expect(labels).to eq(['final-notice'])
    at.call(8) { expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'written 8 days ago and never sent' }
    at.call(10) { FDB::Tracker.mark_sent(state, [ref]) } # it went on day 10, so the broker has until day 17
    expect(request['notice_due']).to eq(start + 17 * FDB::Clock::DAY)
    at.call(16) { expect(FDB::Tracker.chase(state)['complaints']).to eq([]) }
    at.call(18) { expect(FDB::Tracker.chase(state)['complaints'][0]['why']).to eq('refused twice and ignored the final notice') }
    # A reminder is the same: written on day 0, sent on day 20, ignored only from day 20 + SILENCE_DAYS.
    quiet = sent_request('california')
    quiet['due_at'] = FDB::Clock.now - 1
    FDB::Tracker.chase(state)
    at.call(20) do
      expect(refs_of(FDB::Tracker.chase(state)['complaints'])).not_to include(quiet['ref']), 'still waiting to go'
      FDB::Tracker.mark_sent(state, [quiet['ref']])
    end
    at.call(20 + FDB::Tracker::SILENCE_DAYS - 1) { expect(refs_of(FDB::Tracker.chase(state)['complaints'])).not_to include(quiet['ref']) }
    at.call(20 + FDB::Tracker::SILENCE_DAYS + 1) { expect(refs_of(FDB::Tracker.chase(state)['complaints'])).to include(quiet['ref']) }
  end

  it 'never tells a broker that wrote back that it did not answer' do
    request = sent_request('california')
    FDB::Replies.read_reply(state, request['ref'], 'To process your request, please provide a copy of a government-issued photo ID.')
    request['due_at'] = FDB::Clock.now - 1
    reminder = FDB::Tracker.chase(state)['reminders'][0]
    expect(reminder['body']).not_to include('no answer'), 'they did answer: a broker could wave the reminder away on that'
    expect(reminder['body']).to include('you have not confirmed that it was carried out')
    FDB::Tracker.mark_sent(state, [request['ref'] + ':answer-wants_id', request['ref'] + ':reminder']) # the answer and the reminder went
    request['reminded'] = FDB::Clock.now - 40 * FDB::Clock::DAY
    expect(FDB::Tracker.chase(state)['complaints'][0]['why']).to eq('did not carry it out, even after a reminder')
  end

  it 'keeps the state over a restart, in one plain file' do
    sent_request
    FDB::Storage.save(state)
    again = FDB::Storage.load
    expect(again).to eq(state)
    expect(FDB::Tracker.status(again)['by_state']).to eq({ 'sent, waiting' => 1 })
    expect(home.children.select(&:file?).map { |p| p.basename.to_s }).to eq(['state.json'])
  end

  it 'does not end the request at a form that demands ID' do
    # 1. They already had the request by email and sent you to a form that wants ID: the demand is answered.
    request = sent_request('california')
    FDB::Replies.read_reply(state, request['ref'], 'Please submit your request through our privacy portal.')
    expect(request['state']).to eq('form')
    result = FDB::Tracker.form_demands_id(state, request['ref'])
    expect(result['kind']).to eq('wants_id')
    expect(result['answer']['body']).to include('I do not agree to send one')
    expect(request['state']).to eq('answered')
    expect(labels).to eq(['answer-wants_id'])
    # 2. A broker that also has an email address, and whose form was never submitted: the letter goes by email and says why.
    state['brokers']['me-both'] = { 'name' => 'Both Ways Broker', 'email' => 'privacy@both.example.com', 'website' => 'both.example.com',
                                    'rights_url' => 'both.example.com/privacy', 'source' => 'added by you' }
    ref = FDB::Records.new_ref
    state['requests'][ref] = { 'ref' => ref, 'broker' => 'me-both', 'law' => 'ccpa', 'state' => 'draft', 'via' => 'form', 'subject' => 'x', 'body' => 'x',
                               'sent_at' => 0, 'due_at' => 0, 'answers' => [] }
    result = FDB::Tracker.form_demands_id(state, ref)
    moved = state['requests'][ref]
    expect([moved['state'], moved.key?('via')]).to eq(['draft', false])
    expect(moved['body']).to include('will not accept this request without a government identity document')
    expect(moved['body']).to include('1798.105')
    expect(refs_of(FDB::Records.unsent(state))).to include(ref), 'it is on the send page now'
    expect(result['meaning']).to include('send page')
    # 3. No email anywhere and the only form wants ID: that is a refusal, and the regulator is next.
    state['brokers']['me-wall'] = { 'name' => 'Form Only Broker', 'email' => '', 'website' => 'wall.example.com', 'rights_url' => '', 'source' => 'added by you' }
    wall = FDB::Tracker.prepare_forms(state, 5)[0]
    result = FDB::Tracker.form_demands_id(state, wall['ref'])
    expect(wall['state']).to eq('id_wall')
    expect(result['meaning']).to include('Complain to the California Privacy Protection Agency')
    complaints = FDB::Tracker.chase(state)['complaints'].select { |c| c['ref'] == wall['ref'] }
    expect(complaints[0]['why']).to eq('takes requests only through a form that demands an identity document')
    expect(complaints[0]['include']).to include('screenshot of the form')
    expect(FDB::Tracker.status(state)['by_state']).to include('their only form demands ID')
    # A request that is not on a form cannot be marked this way.
    other = FDB::Tracker.prepare(state, 1)[0]
    expect { FDB::Tracker.form_demands_id(state, other['ref']) }.to raise_error(FDB::Errors::Oops)
    expect { FDB::Tracker.form_demands_id(state, 'req-nope') }.to raise_error(FDB::Errors::Oops)
  end

  it 'does the whole routine with one command, again and again' do
    person('california')
    FDB::Storage.save(state)
    FDB::Registry.bundled_list = home.join('none.json') # and the specs have no connection
    first = FDB::Tracker.routine(state, 5)
    expect([first['letters_written'], first['waiting_to_send'], first['sent']]).to eq([5, 5, []])
    expect(first['notes'][0]).to include('not refreshed'), 'a list that cannot be refreshed does not stop the run'
    expect(File.exist?(first['send_page']) && File.exist?(first['forms_page'])).to be(true)
    again = FDB::Tracker.routine(state, 5)
    expect(again['letters_written']).to eq(5), 'the next five brokers, never the same ones'
    expect(state['requests'].values.map { |r| r['broker'] }.uniq.size).to eq(10)
    # A late broker gets its reminder on the next run, once.
    ref = state['requests'].keys.first
    FDB::Tracker.mark_sent(state, [ref])
    state['requests'][ref]['due_at'] = FDB::Clock.now - 1
    expect(FDB::Tracker.routine(state, 0)['reminders_written']).to eq(1)
    expect(FDB::Tracker.routine(state, 0)['reminders_written']).to eq(0)
    # Asked to send with no password set: nothing goes out, and it says why.
    quiet = FDB::Tracker.routine(state, 0, send: true)
    expect(quiet['sent']).to eq([])
    expect(quiet['notes'].last).to include('Nothing was sent')
    # With the password set, it sends and records.
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@gmail.com', 'Sampleville', 'CA', 'USA', 'california')
    seen = mail_server
    ENV['FDB_SMTP_PASS'] = 'app-password-for-test'
    sent = FDB::Tracker.routine(state, 0, send: true)
    ENV.delete('FDB_SMTP_PASS')
    expect(sent['sent'].size).to eq(seen['messages'].size)
    expect(seen['messages']).not_to be_empty
    expect(sent['waiting_to_send']).to eq(0)
    FDB::Storage.save(state)
    expect(output_of { expect(FDB::CLI.main(%w[auto --limit 2])).to eq(0) }).to include('Letters written:         2')
    ENV['FDB_HOME'] = Dir.mktmpdir(nil, folder)
    expect(output_of { expect(FDB::CLI.main(['auto'])).to eq(1), 'before setup it explains itself' }).to include('setup')
  end

  it 'never queues a broken reminder for an overdue form-only broker' do
    person('california')
    state['brokers']['form-only'] = { 'name' => 'Form Only Broker Inc', 'email' => '', 'website' => 'https://formonly.example.com', 'rights_url' => 'https://formonly.example.com/privacy' }
    sheet = FDB::Tracker.prepare_forms(state, 1)[0]
    FDB::Tracker.mark_sent(state, [sheet['ref']])
    sheet['due_at'] = FDB::Clock.now - 1
    shown = output_of { FDB::Commands.do_chase(state) }
    expect(shown).to include('placed on your forms page')
    expect(shown).to include('forms.html')
    expect(state.fetch('mail', [])).to eq([])
    expect(FDB::Records.unsent(state)).to eq([])
    expect(sheet['state']).to eq('form')
    expect(sheet['reminded']).to be_truthy
    page = FDB::Storage.home.join('outbox', 'forms.html').read
    expect(page).to include('Form Only Broker Inc')
    expect(page).to include('<small>reminder</small>')
    expect(FDB::Tracker.chase(state)).to eq({ 'reminders' => [], 'complaints' => [] }), 'no duplicate reminder or premature complaint before submitting'
    expect(FDB::Tracker.mark_sent(state, [sheet['ref']])).to eq([sheet['ref']])
    expect(sheet['state']).to eq('sent')
    expect(sheet['due_at'] - sheet['reminded']).to eq(FDB::Tracker::SILENCE_DAYS * FDB::Clock::DAY)
    expect(FDB::Tracker.chase(state)).to eq({ 'reminders' => [], 'complaints' => [] }), 'not before SILENCE_DAYS after the reminder'
    sheet['reminded'] = FDB::Clock.now - (FDB::Tracker::SILENCE_DAYS + 1) * FDB::Clock::DAY
    chased = FDB::Tracker.chase(state)
    expect(chased['reminders']).to eq([])
    expect(chased['complaints'].size).to eq(1)
    expect(chased['complaints'][0].slice('ref', 'why', 'regulator'))
      .to eq({ 'ref' => sheet['ref'], 'why' => 'never answered, even after a reminder', 'regulator' => 'the California Privacy Protection Agency' })
    expect(state.fetch('mail', [])).to eq([])
    # Without a governing law there is a form reminder, then no regulator complaint and still no broken email.
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'other')
    state['brokers']['form-other'] = { 'name' => 'Form Only Other LLC', 'email' => '', 'website' => 'https://otherform.example.com' }
    other_sheet = FDB::Tracker.prepare_forms(state, 1, 'other')[0]
    FDB::Tracker.mark_sent(state, [other_sheet['ref']])
    other_sheet['due_at'] = FDB::Clock.now - 1
    chased_other = FDB::Tracker.chase(state)
    expect(refs_of(chased_other['reminders'])).to eq([other_sheet['ref']])
    expect(chased_other['reminders'][0]).not_to include('to')
    expect(chased_other['reminders'][0]['form']).to eq('https://otherform.example.com')
    FDB::Tracker.mark_sent(state, [other_sheet['ref']])
    other_sheet['reminded'] = FDB::Clock.now - (FDB::Tracker::SILENCE_DAYS + 1) * FDB::Clock::DAY
    expect(FDB::Tracker.chase(state)['complaints'].select { |c| c['ref'] == other_sheet['ref'] }).to eq([])
    expect(state.fetch('mail', [])).to eq([])
  end

  it 'logs a repeated mark sent once, and clears queued mail for a dead address' do
    request = sent_request('california')
    draft = FDB::Tracker.prepare(state, 1)[0]
    expect(FDB::Tracker.mark_sent(state, [draft['ref'], draft['ref']])).to eq([draft['ref']])
    expect(draft['log'].count { |line| line.include?('Sent.') }).to eq(1)
    FDB::Replies.read_reply(state, request['ref'], 'Please send a copy of your passport.')
    expect(labels).to eq(['answer-wants_id'])
    FDB::Roster.take(state, { request['broker'] => { 'name' => state['brokers'][request['broker']]['name'], 'email' => '', 'website' => 'https://broker1.example.com' } })
    expect(state['mail']).to eq([])
    expect(FDB::Records.unsent(state)).to eq([])
  end
end
