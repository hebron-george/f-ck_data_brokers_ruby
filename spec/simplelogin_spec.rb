# frozen_string_literal: true

# The recipient changes only on the wire. No network calls or real API keys.
RSpec.describe 'SimpleLogin' do
  let(:alias_data) { { 'id' => 13, 'email' => 'alias@example.net', 'enabled' => true, 'mailboxes' => [{ 'email' => 'avery@example.com' }] } }
  let(:contact) { { 'contact' => broker['email'], 'reverse_alias_address' => 'reply+contact@example.net', 'block_forward' => false } }
  attr_reader :letter, :broker

  before do
    person
    state['profile'].merge!('email2' => 'old@example.org', 'reply_only' => true)
    @letter = FDB::Tracker.prepare(state, 1)[0]
    FDB::Storage.save(state)
    output_of { expect(FDB::CLI.main(%w[setup --simplelogin auto])).to eq(0) }
    self.state = FDB::Storage.load
    @letter = state['requests'][@letter['ref']]
    @broker = state['brokers'][@letter['broker']]
    ENV['FDB_SMTP_HOST'] = 'mail.example.com'
    ENV['FDB_SIMPLELOGIN_API_KEY'] = 'only-in-memory'
  end

  it 'keeps aliases on in the review instructions' do
    shown = output_of { FDB::Commands.do_letters(state, 1, '') }
    result = FDB::MCPServer.call_tool('fdb_write_letters', { 'limit' => 1 })
    [shown, result['next']].each do |instructions|
      expect(instructions).to include('SimpleLogin')
      expect(instructions).not_to include('click one button')
    end
  end

  it "reuses a broker's alias and records each acceptance" do
    page = File.read(FDB::Pages.write_send_page(state), encoding: 'UTF-8')
    expect(page).not_to include('mailto:')
    expect(page).to include('SimpleLogin')
    seen = mail_server
    calls, answers = [], [alias_data, contact, alias_data, contact]
    allow(FDB::MailAPI).to receive(:request) do |*args, **_options|
      calls << args
      answers.shift
    end
    FDB::Tracker.send_all(state, 20, 'app-password-for-test')
    letter['due_at'] = 1
    FDB::Tracker.chase(state)
    FDB::Tracker.send_all(state, 20, 'app-password-for-test')
    expect(calls.map { |args| args[1] }).to eq(['/api/alias/random/new', '/api/aliases/13/contacts', '/api/aliases/13', '/api/aliases/13/contacts'])
    expect(JSON.parse(calls[1][3])).to eq({ 'contact' => broker['email'] })
    expect(seen['messages'].size).to eq(2)
    seen['messages'].each do |message|
      expect(message['To']).to eq(contact['reverse_alias_address'])
      expect(message['From']).to eq('avery@example.com')
      expect(message['Bcc']).to be_nil
      expect(message.content).not_to include('avery@example.com')
    end
    first = seen['messages'][0].content
    expect(first).to include('alias@example.net')
    expect(first).to include('old@example.org')
    expect(JSON.generate(FDB::Storage.load)).not_to include('only-in-memory')
    expect(broker['email']).to eq(contact['contact'])
    expect(FDB::Records.unsent(state)).to be_empty
  end

  it 'never sends directly or marks an address dead on a failure' do
    seen = mail_server(refuse: [contact['reverse_alias_address']])
    [contact.merge('block_forward' => true), contact.merge('contact' => 'other@example.com'),
     contact.merge('reverse_alias_address' => 'a@example.com, b@example.com'), contact].each do |answer|
      allow(FDB::SimpleLogin).to receive(:api).and_return(alias_data, answer)
      expect { FDB::Tracker.send_all(state, 20, 'app-password-for-test') }.to raise_error(FDB::Errors::Oops)
      expect(letter['state']).to eq('draft')
      expect(FDB::Records.unsent(state).size).to eq(1)
    end
    expect(FDB::Storage.load['simplelogin_aliases'][letter['broker']]['id']).to eq(13)
    allow(FDB::SimpleLogin).to receive(:api).and_call_original
    ENV['FDB_SIMPLELOGIN_API_KEY'] = ''
    expect { FDB::Tracker.send_all(state, 20, 'app-password-for-test') }.to raise_error(FDB::Errors::Oops)
    expect(seen['messages']).to be_empty
  end

  it 'checks the identity and owning mailbox of a fixed alias' do
    output_of { FDB::SimpleLogin.configure(state, '13') }
    [alias_data.merge('id' => 14), alias_data.merge('enabled' => false), alias_data.merge('mailboxes' => [{ 'email' => 'other@example.com' }])].each do |answer|
      asked = []
      allow(FDB::SimpleLogin).to receive(:api) do |*args|
        asked << args
        answer
      end
      expect { FDB::SimpleLogin.route(state, FDB::Records.unsent(state)[0]) }.to raise_error(FDB::Errors::Oops)
      expect(asked).to eq([['aliases/13']])
    end
    expect { FDB::SimpleLogin.configure(state, '../1') }.to raise_error(FDB::Errors::Oops)
    state['profile']['email'] = 'other@example.com'
    expect { FDB::SimpleLogin.route(state, FDB::Records.unsent(state)[0]) }.to raise_error(FDB::Errors::Oops)
  end

  it 'does not follow redirects or echo credentials from the API' do
    connections = 0
    allow(FDB::MailAPI).to receive(:transport).and_return(lambda do |_host, _path, _headers, _body, _limit|
      connections += 1
      [307, '{"error":"only-in-memory"}']
    end)
    expect { FDB::SimpleLogin.api('aliases/13') }.to raise_error(FDB::Errors::Oops) { |problem| expect(problem.message).not_to include('only-in-memory') }
    expect(connections).to eq(1)
  end
end
