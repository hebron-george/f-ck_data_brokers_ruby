# frozen_string_literal: true

# The MCP server: what an AI can do, and what it cannot do without the person.
RSpec.describe 'the MCP server' do
  def call(tool, **args)
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call', 'params' => { 'name' => tool, 'arguments' => args.transform_keys(&:to_s) } })['result']
    [result['isError'], result['content'][0]['text']]
  end

  it "keeps an AI from sending without the person's app password" do
    person
    FDB::Tracker.prepare(state, 1)
    FDB::Storage.save(state)
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call', 'params' => { 'name' => 'fdb_send', 'arguments' => {} } })['result']
    expect(result['isError']).to be(true)
    expect(result['content'][0]['text']).to include('only the person can create')
    expect(FDB::Storage.load['requests'].values.map { |r| r['state'] }.uniq).to eq(['draft'])
  end

  it 'lets an AI run the whole thing over MCP' do
    rpc = lambda do |method, params = nil, ident = 1|
      FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => ident, 'method' => method }.merge(params ? { 'params' => params } : {}))
    end
    hello = rpc.call('initialize', { 'protocolVersion' => '2025-06-18', 'capabilities' => {}, 'clientInfo' => { 'name' => 'test', 'version' => '0' } })['result']
    expect(hello['protocolVersion']).to eq('2025-06-18')
    expect(hello['serverInfo']['name']).to eq('fuck_data_brokers')
    expect(FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'method' => 'notifications/initialized' })).to be_nil
    tools = rpc.call('tools/list')['result']['tools']
    expect(tools.map { |t| t['name'] }).to eq(FDB::MCPServer::TOOLS.map(&:first))
    tools.each { |tool| expect(tool['inputSchema']['type']).to eq('object') }
    expect(rpc.call('nope')['error']['code']).to eq(-32_601)
    failed, text = call('fdb_write_letters')
    expect(failed).to be(true)
    expect(text).to include('setup')
    failed, = call('fdb_setup', name: 'Avery Exampleton', email: 'avery@example.com', place: 'canada_other')
    expect(failed).to be(false)
    failed, = call('fdb_add_broker', name: 'Example Broker', email: 'privacy@broker.example.com')
    expect(failed).to be(false)
    _, text = call('fdb_write_letters')
    letters = JSON.parse(text)
    expect(letters['written']).to eq(1)
    expect(File.exist?(letters['send_page'])).to be(true)
    ref = letters['letters'][0]['ref']
    expect(JSON.parse(call('fdb_mark_sent', refs: 'all')[1])['marked_sent']).to eq([ref])
    failed, text = call('fdb_read_reply', ref: ref, text: 'We are unable to process your request.')
    expect(failed).to be(false)
    expect(JSON.parse(text)['kind']).to eq('refused')
    expect(JSON.parse(call('fdb_status')[1])['requests']).to eq(1)
    expect(call('fdb_read_reply', ref: 'req-nope', text: 'x')[0]).to be(true)
  end

  it "lets an AI read the mailbox only with the person's app password" do
    expect(FDB::MCPServer::TOOLS.map(&:first)).to include('fdb_check_inbox')
    request = sent_request('california')
    FDB::Storage.save(state)
    looked = []
    allow(FDB::Inbound).to receive(:inbox) do |inbox_state, password = nil, **_options|
      looked << password
      inbox_state['read'] = ['<one@example.com>']
      [{ 'ref' => request['ref'], 'broker' => 'Example Broker 1', 'kind' => 'wants_id', 'meaning' => 'They want ID.', 'answer' => { 'subject' => 'Re: x', 'body' => 'No.' } },
       { 'ref' => request['ref'], 'broker' => 'Example Broker 1', 'kind' => 'stranger', 'meaning' => 'Someone else wrote.', 'answer' => nil }]
    end
    failed, text = call('fdb_check_inbox')
    expect(failed).to be(true), "without the person's app password the mailbox is not touched"
    expect(text).to include('FDB_SMTP_PASS')
    expect(looked).to eq([])
    ENV['FDB_SMTP_PASS'] = 'app-password-for-test'
    failed, text = call('fdb_check_inbox')
    expect(failed).to be(false)
    result = JSON.parse(text)
    expect(looked).to eq([nil]), 'the password comes from the environment, never from the AI'
    expect(result['new_replies']).to eq(2)
    expect(result['replies'].map { |item| item['kind'] }).to eq(%w[wants_id stranger])
    expect(File.exist?(result['send_page'])).to be(true), 'an answer was written, so the send page is offered'
    expect(result['next']).to include('not sent')
    expect(FDB::Storage.load['read']).to eq(['<one@example.com>']), 'what was read is remembered, so nothing is read twice'
    expect(JSON.generate(FDB::Storage.load)).not_to include('app-password-for-test')
    allow(FDB::Tracker).to receive(:routine) { |_state, _limit = 20, send: false, read: false| { 'read' => read, 'send' => send } }
    expect(JSON.parse(call('fdb_routine', read_inbox: 'yes')[1])).to eq({ 'read' => true, 'send' => false }), 'the routine reads when asked and still never sends'
    expect(JSON.parse(call('fdb_routine')[1])).to eq({ 'read' => false, 'send' => false })
  end

  it 'records queued follow-up mail and drafts with mark_sent all' do
    request = sent_request('california')
    ref = request['ref']
    draft = FDB::Tracker.prepare(state, 1)[0]
    state['brokers']['form-a'] = { 'name' => 'Alpha Forms Inc', 'email' => '', 'website' => 'https://form-a.example.com' }
    form_req = FDB::Tracker.prepare_forms(state, 1)[0]
    request['due_at'] = FDB::Clock.now - 1
    FDB::Tracker.chase(state)
    FDB::Storage.save(state)
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call', 'params' => { 'name' => 'fdb_mark_sent', 'arguments' => { 'refs' => 'all' } } })['result']
    expect(result['isError']).to be(false)
    marked = JSON.parse(result['content'][0]['text'])['marked_sent']
    expect(marked).to eq([draft['ref'], ref + ' (reminder)'])
    after = FDB::Storage.load
    expect(after['mail']).to eq([])
    expect(after['requests'][draft['ref']]['state']).to eq('sent')
    expect(after['requests'][form_req['ref']]['state']).to eq('draft')
    expect(after['requests'][ref]['log'].any? { |entry| entry.include?('Reminder sent.') }).to be(true)
  end
end
