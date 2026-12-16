# frozen_string_literal: true

require 'tempfile'

# The command line: every command answers in plain words, never a stack trace.
RSpec.describe 'the command line' do
  it 'explains how to choose the output folder in its help' do
    before, $stdout = $stdout, StringIO.new
    expect { FDB::CLI.main(['--help']) }.to raise_error(SystemExit) { |stop| expect(stop.status).to eq(0) }
    shown = $stdout.string
    $stdout = before
    expect(shown).to include('FDB_HOME')
    expect(shown).to include('~/.fuck_data_brokers')
  ensure
    $stdout = before
  end

  it 'never ends in a stack trace' do
    run = lambda do |argv, typed = []|
      typing(*typed)
      code = nil
      shown = output_of { code = FDB::CLI.main(argv) }
      [code, shown]
    end
    expect(run.call([], %w[9 x])[0]).to be_nil, 'the menu ends quietly when input ends'
    code, shown = run.call(['setup'], ['Avery Exampleton'])
    expect(code).to eq(130)
    expect(shown).to include('Stopped. Nothing was lost.')
    expect(run.call(['letters'])[0]).to eq(1), 'a command before setup explains itself'
    expect(FDB::Outbound.explain(FDB::Outbound::SMTPAuthenticationError.new(535, 'no'))).to include('app password, not your normal one')
  end

  it 'does not crash on a console that cannot print a broker name' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'other')
    FDB::Roster.add_broker(state, "Café Data ’Broker’", 'privacy@broker.example.com')
    FDB::Storage.save(state)
    before = $stdout
    Tempfile.create('ascii-console') do |file|
      $stdout = File.open(file.path, 'w:US-ASCII')
      expect(FDB::CLI.main(['letters'])).to eq(0)
    ensure
      $stdout.close unless $stdout.equal?(before)
      $stdout = before
    end
  end

  it 'offers the new choices from the command line and to an AI' do
    person
    FDB::Storage.save(state)
    text = output_of do
      expect(FDB::CLI.main(['find', 'broker 7'])).to eq(0)
      expect(FDB::CLI.main(['skip', 'broker 7'])).to eq(0)
      expect(FDB::CLI.main(%w[letters --limit 50 --match broker])).to eq(0)
      expect(FDB::CLI.main(['skip', 'broker 7', '--undo'])).to eq(0)
    end
    expect(text).to include('Example Broker 7  <privacy@broker7.example.com>  not asked yet')
    expect(text).to include('Skipping 1 brokers: Example Broker 7')
    expect(text).to include('Wrote 29 letters')
    expect(text).to include('any second email, locality, region and country or territory you supplied')
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call', 'params' => { 'name' => 'fdb_find_brokers', 'arguments' => { 'text' => 'broker 7' } } })['result']
    expect(result['isError']).to be(false)
    expect(JSON.parse(result['content'][0]['text'])['brokers'][0]['status']).to eq('not asked yet')
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 2, 'method' => 'tools/call', 'params' => { 'name' => 'fdb_form_demands_id', 'arguments' => { 'ref' => 'req-nope' } } })['result']
    expect(result['isError']).to be(true)
  end

  it 'supports --match for forms' do
    person('california')
    [['form-a', 'Alpha Forms Inc'], ['form-b', 'Beta Lookup LLC'], ['form-c', 'Gamma Forms Ltd']].each do |key, name|
      state['brokers'][key] = { 'name' => name, 'email' => '', 'website' => 'https://' + key + '.example.com' }
    end
    FDB::Storage.save(state)
    shown = output_of { expect(FDB::CLI.main(%w[forms --match nobody])).to eq(0) }
    expect(shown).to include('matching "nobody"')
    shown = output_of { expect(FDB::CLI.main(%w[forms --match beta])).to eq(0) }
    expect(shown).to include('1 brokers insist on their own form')
    loaded = FDB::Storage.load
    expect(loaded['requests'].values.map { |r| loaded['brokers'][r['broker']]['name'] }).to eq(['Beta Lookup LLC'])
    page = File.read(File.join(FDB::Storage.home, 'outbox', 'forms.html'), encoding: 'UTF-8')
    expect(page).to include('Beta Lookup LLC')
    expect(page).not_to include('Alpha Forms Inc')
    expect(page).not_to include('Gamma Forms Ltd')
  end

  it 'never advertises form sheets as unsent email' do
    person
    state['brokers'] = { 'me-form' => { 'name' => 'Form Only', 'email' => '', 'website' => 'https://form.example.com' } }
    sheet = FDB::Tracker.prepare_forms(state)[0]
    FDB::Storage.save(state)
    run = lambda do |*args|
      output_of { expect(FDB::CLI.main(args)).to eq(0) }
    end
    %w[list find status].each do |command|
      shown = run.call(command)
      expect(shown).to include('form sheet written, not submitted')
      expect(shown).not_to include('letter written, not sent')
    end
    allow(FDB::Prompts).to receive(:input).and_raise(RuntimeError, 'no question should be asked')
    expect(FDB::Outbound).not_to receive(:smtp_send)
    %w[letters send].each { |command| expect(run.call(command)).to include('forms --limit 0') }
    expect(FDB::Tracker.send_all(state)).to eq([])
    run.call('sent', 'all')
    expect(run.call('list')).to include('form sheet written')
    run.call('sent', sheet['ref'])
    expect(run.call('list')).to include('sent, waiting')
    expect(run.call('send')).not_to include('forms --limit 0')
  end

  it "lists every request with the broker's own number and hides the companies to share" do
    # Issue 115: one line per request, the broker's number beside ours; --hide leaves the companies out of a list to share.
    request = sent_request('california')
    ref, broker = request['ref'], state['brokers'][request['broker']]
    draft = FDB::Tracker.prepare(state, 1)[0]
    FDB::Replies.read_reply(state, ref, 'Re: ' + request['subject'] + "\n\nWe have received your request. Your request ID is DSR-10447.")
    FDB::Storage.save(state)
    run = lambda do |*argv, code: 0|
      output_of { expect(FDB::CLI.main(['list', *argv])).to eq(code) }
    end
    shown = run.call
    line = shown.lines.find { |l| l.include?(ref) }
    expect(['DSR-10447', broker['name'], 'they said "received"'].all? { |part| line.include?(part) }).to be(true), line
    expect(shown).to include(draft['ref'] + '  not sent')
    expect(shown).to include('2 requests.')
    hidden = run.call('--hide')
    expect(hidden).not_to include(broker['name'])
    expect(hidden).not_to include('DSR-10447')
    expect(hidden).to include('on record')
    expect(hidden).to include('company 1')
    expect(run.call('no company is called this')).to include('No requests to a company whose name contains')
    expect(run.call('--theirs', ref, 'CASE 4411')).to include('Noted: ' + ref + ' is CASE 4411 to them.')
    expect(FDB::Storage.load['requests'][ref]['their_ref']).to eq('CASE 4411')
    expect(run.call('--theirs', 'req-00000000', '1', code: 1)).to include('No request with reference req-00000000')
    shown = output_of { FDB::CLI.main(['find', broker['name']]) }
    expect(shown).to include('their number CASE 4411')
    # Fifty to a page; a page past the last shows the last.
    loaded = FDB::Storage.load
    expect([1, 2, 99].map { |page| FDB::Tracker.listing(loaded, '', page, false, 1)['page'] }).to eq([1, 2, 2])
    expect(FDB::Tracker.listing(loaded, '', 1, false, 1)['pages']).to eq(2)
  end

  it 'offers the requests a reply without its reference may answer' do
    # Issue 115: the broker rewrote the subject line. "find" shows each letter's reference, and "reply" offers the
    # requests to the company the reply names, by number.
    request = sent_request('california')
    broker = state['brokers'][request['broker']]
    FDB::Storage.save(state)
    shown = output_of { expect(FDB::CLI.main(['find', broker['name']])).to eq(0) }
    expect(shown).to include("\n      " + request['ref'] + '  sent ')
    reply = home.join('reply.txt')
    File.write(reply, 'From: privacy@' + broker['email'].split('@')[1] + "\nSubject: Your privacy request\n\nYour information has been deleted.")
    allow(FDB::Prompts).to receive(:input).and_return('1')
    shown = output_of { expect(FDB::CLI.main(['reply', reply.to_s])).to eq(0) }
    expect(shown).to include('  1. ' + request['ref'] + '  ' + broker['name'] + '  sent ')
    expect(FDB::Storage.load['requests'][request['ref']]['state']).to eq('done')
  end

  it 'records and reports queued follow-up mail with "sent all"' do
    request = sent_request('california')
    ref = request['ref']
    FDB::Replies.read_reply(state, ref, 'Please send a copy of your passport.')
    expect(state['mail'].map { |m| m['label'] }).to eq(['answer-wants_id'])
    FDB::Storage.save(state)
    shown = output_of { expect(FDB::CLI.main(%w[sent all])).to eq(0) }
    expect(shown).to include('Marked as sent: ' + ref + ' (answer-wants_id)')
    expect(shown).not_to include('nothing')
    reloaded = FDB::Storage.load
    expect(reloaded['mail']).to eq([])
    expect(reloaded['requests'][ref]['log'].any? { |entry| entry.include?('Answer wants id sent.') }).to be(true)
  end
end
