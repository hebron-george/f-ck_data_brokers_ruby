# frozen_string_literal: true

require 'digest'
require 'net/http'
require 'uri'

# Exercise mail APIs with simulated responses only.
RSpec.describe 'mail APIs' do
  # MailAPI.request answers these, in order; an exception in the list is raised instead. Returns the calls made.
  def api_answers(*answers)
    calls = []
    queue = answers.flatten(1)
    allow(FDB::MailAPI).to receive(:request) do |*args, **options|
      calls << [args, options]
      raise 'no more requests were expected' if queue.empty?

      answer = queue.shift
      raise answer if answer.is_a?(Exception)

      answer
    end
    calls
  end

  def unpadded64(text)
    (text.tr('-_', '+/') + '=' * (-text.length % 4)).unpack1('m')
  end

  describe 'Gmail' do
    it 'stops on incomplete metadata without printing provider data' do
      [[FDB::Gmail::Client, [{ 'messages' => [{ 'id' => 'one' }] }, { 'payload' => { 'headers' => [] }, 'internalDate' => 'private-value' }]],
       [FDB::Gmail::Client, [{ 'messages' => [{ 'id' => '..' }] }]],
       [FDB::CloudMail::Graph, [{ 'value' => [{ 'id' => 'one', 'receivedDateTime' => 'private-value' }] }]],
       [FDB::CloudMail::Graph, [{ 'value' => [{ 'id' => 'one', 'receivedDateTime' => '2026-12-14T12:30:00Z', 'from' => 'private-value' }] }]]].each do |provider, responses|
        api_answers([{}] + responses)
        expect { provider.new('token').messages(0).to_a }.to raise_error(FDB::Errors::Oops) { |caught| expect(caught.message).not_to include('private-value') }
      end
    end

    it 'takes only the original state at the callback, and binds the code to the verifier' do
      links = Queue.new
      allow(FDB::Gmail).to receive(:puts) { |text| links << text }
      expect(Socket).not_to receive(:gethostname) # loopback sign-in must not wait for a name lookup
      pending = Thread.new { FDB::Gmail.authorization('client', true) }
      link = Timeout.timeout(5) { links.pop }
      url = URI(link.lines.last.strip)
      args = URI.decode_www_form(url.query).group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
      redirect = URI(args['redirect_uri'][0])
      [['wrong', 400], [args['state'][0], 200]].each do |state_value, status|
        response = Net::HTTP.start('127.0.0.1', redirect.port, open_timeout: 5, read_timeout: 5) do |http|
          http.get('/?code=sample&state=' + state_value)
        end
        expect(response.code.to_i).to eq(status)
      end
      answer = Timeout.timeout(5) { pending.value }
      expect(answer['code']).to eq('sample')
      expect(redirect.host).to eq('127.0.0.1')
      expect(args['code_challenge']).to eq([FDB::Gmail.encoded(Digest::SHA256.digest(answer['code_verifier']))])
      expect(args['access_type']).to eq(['offline'])
      expect(args['scope'][0]).not_to include('modify')
    end

    it 'sends through the API and reads only matched mail' do
      person
      FDB::MailSettings.save({ 'transport' => 'gmail', 'client_id' => 'desktop', 'email' => 'avery@example.com' })
      letter = FDB::Tracker.prepare(state, 1)[0]
      profile = { 'emailAddress' => 'avery@example.com' }
      ENV['FDB_GMAIL_ACCESS_TOKEN'] = 'fake'
      calls = api_answers(profile, { 'id' => 'sent' })
      expect(FDB::Tracker.send_all(state)).to eq([letter['ref']])
      route = calls.last[0]
      expect(route[1]).to end_with('/messages/send')
      expect(unpadded64(JSON.parse(route[3])['raw'])).to include(letter['ref'])
      sender = state['brokers'][letter['broker']]['email']
      raw = format("From: %s\r\nSubject: Re: %s\r\nMessage-ID: <reply>\r\n\r\nWe have deleted your record.", sender, letter['ref'])
      head = lambda do |address, subject|
        { 'internalDate' => '1780000000000', 'payload' => { 'headers' => [{ 'name' => 'From', 'value' => address }, { 'name' => 'Subject', 'value' => subject },
                                                                          { 'name' => 'Message-ID', 'value' => '<reply>' }] } }
      end
      calls = api_answers(profile, { 'messages' => [{ 'id' => 'one' }], 'nextPageToken' => 'abc' }, head.call('other@example.org', 'unrelated'),
                          { 'messages' => [{ 'id' => 'two' }] }, head.call(sender, letter['ref']), { 'raw' => FDB::Gmail.encoded(raw) })
      expect(FDB::Inbound.inbox(state).map { |r| r['kind'] }).to eq(['done'])
      expect(calls[3][0][1]).to include('pageToken=abc')
      expect(calls.map { |args, _| args[1] }.select { |path| path.include?('format=raw') }).to eq(['/gmail/v1/users/me/messages/two?format=raw'])
      expect(calls.all? { |args, _| args.size == 3 }).to be(true)
    end

    it 'sends the client secret and refresh token only to Google' do
      ENV['FDB_GMAIL_CLIENT_SECRET'] = 'fake'
      calls = api_answers({})
      FDB::Gmail.google({ 'client_id' => 'test' }, 'refresh')
      host, path, _, body = calls.last[0]
      expect([host, path]).to eq(['oauth2.googleapis.com', '/token'])
      expect(body).to include('grant_type=refresh_token')
      expect(body).to include('client_secret=fake')
    end
  end

  describe 'Microsoft Graph' do
    let(:settings) { { 'transport' => 'graph', 'tenant' => 'common', 'client_id' => 'fake-app', 'email' => 'avery@example.com' } }

    before do
      person
      FDB::MailSettings.save(settings)
      ENV['FDB_GRAPH_ACCESS_TOKEN'] = 'test-token'
    end

    it 'handles pending and slow_down in the device flow and saves no tokens' do
      FDB::Storage.save(state)
      pending = FDB::MailAPI::Rejected.new('login', 400, '{"error":"authorization_pending"}')
      slow = FDB::MailAPI::Rejected.new('login', 400, '{"error":"slow_down"}')
      grant = { 'device_code' => 'device-value', 'user_code' => 'FAKE-CODE', 'interval' => 2, 'expires_in' => 60 }
      calls = api_answers(grant, pending, slow, { 'access_token' => 'temp-value', 'refresh_token' => 'renew-value' }, { 'mail' => 'avery@example.com' })
      waits = []
      allow(FDB::CloudMail).to receive(:pause).and_return(->(seconds) { waits << seconds })
      allow(FDB::Prompts).to receive(:ask).and_return('fake-app', 'common')
      saved = []
      allow(FDB::Vault).to receive(:access) { |*args| saved << args }
      shown = output_of { expect(FDB::CLI.main(%w[setup --mail graph --remember])).to eq(0) }
      expect(shown).to include('FAKE-CODE')
      expect(waits).to eq([2, 2, 7])
      expect(calls[0][0][3]).to include('offline_access')
      expect(calls[1][0][3]).to include('device_code=device-value')
      expect(saved).to eq([[FDB::MailSettings.load, 'save', 'renew-value']])
      %w[temp-value device-value renew-value].each do |value|
        expect(shown + JSON.generate(FDB::Storage.load) + File.read(File.join(folder, 'mail.json'))).not_to include(value)
      end
    end

    it 'checks the mailbox before sending, and rotates the refresh token' do
      FDB::Tracker.prepare(state, 1)
      calls = api_answers({ 'mail' => 'other@example.com' })
      expect { FDB::Tracker.send_all(state) }.to raise_error(FDB::Errors::Oops)
      expect(calls.size).to eq(1)
      expect(FDB::Records.unsent(state).size).to eq(1)
      remembered = settings.merge('remember' => true)
      ENV['FDB_GRAPH_ACCESS_TOKEN'] = ''
      keychain = []
      allow(FDB::Vault).to receive(:access) do |*args|
        keychain << args
        'old'
      end
      api_answers({ 'refresh_token' => 'new', 'access_token' => 'short' }, { 'mail' => 'avery@example.com' })
      FDB::CloudMail.connect(remembered)
      expect(keychain.last).to eq([remembered, 'save', 'new'])
    end

    it 'saves each accepted message, and a refusal never kills the address' do
      letters = FDB::Tracker.prepare(state, 2)
      calls = api_answers({ 'mail' => 'avery@example.com' }, '', FDB::MailAPI::Rejected.new('graph', 429, ''))
      allow(FDB::Outbound).to receive(:pause).and_return(->(_seconds) {})
      allow(FDB::Outbound).to receive(:smtp_factory).and_return(->(*, **) { raise 'SMTP must not be used' })
      expect { FDB::Tracker.send_all(state) }.to raise_error(FDB::Errors::Oops)
      sent_args, sent_options = calls[1]
      expect(sent_args[1]).to eq('/v1.0/me/sendMail')
      expect(sent_options[:expect]).to eq([202])
      message = FDB::Mime.parse(sent_args[3].unpack1('m'))
      expect(message['Subject']).to include(letters[0]['ref'])
      expect(message['To']).to eq(state['brokers'][letters[0]['broker']]['email'])
      expect(FDB::Storage.load['requests'][letters[0]['ref']]['sent_ids']).to eq([message['Message-ID']])
      expect(FDB::Records.unsent(state).map { |item| item['ref'] }).to eq([letters[1]['ref']])
    end

    it 'pages through the inbox and fetches only candidates, with sender checks' do
      letter = sent_request
      ref = letter['ref']
      sender = state['brokers'][letter['broker']]['email']
      meta = lambda do |number, who, subject|
        { 'from' => { 'emailAddress' => { 'address' => who } }, 'subject' => subject, 'id' => number.to_s, 'internetMessageId' => "<m#{number}>",
          'receivedDateTime' => '2026-12-14T03:21:00.158Z' }
      end
      raw = ->(number, who) { "From: #{who}\r\nMessage-ID: <m#{number}>\r\nSubject: Re: #{ref}\r\n\r\nYour data has been deleted." }
      stranger = 'stranger@example.org'
      link = 'https://graph.microsoft.com' + FDB::CloudMail::Graph::INBOX + '?$skip=2'
      first = { 'value' => [meta.call(1, stranger, 'Other mail'), meta.call(2, stranger, ref)], '@odata.nextLink' => link }
      second = { 'value' => [meta.call(3, sender, ref)] }
      calls = api_answers({ 'mail' => 'avery@example.com' }, first, raw.call(2, stranger), second, raw.call(3, sender))
      results = FDB::Inbound.inbox(state)
      expect(results.map { |r| r['kind'] }).to eq(%w[stranger done])
      expect(letter['state']).to eq('done')
      expect(calls.map { |args, _| args[1] }.select { |path| path.include?('$value') }).to eq(['/v1.0/me/messages/2/$value', '/v1.0/me/messages/3/$value'])
      api_answers({ 'mail' => 'avery@example.com' }, first, second)
      expect(FDB::Inbound.inbox(state)).to eq([])
    end

    it 'cannot be redirected to hand over the bearer token, and MCP cannot start a sign-in' do
      sent_request
      FDB::Storage.save(state)
      page = { 'value' => [], '@odata.nextLink' => 'https://other.example.com/v1.0/me/messages' }
      calls = api_answers({ 'mail' => 'avery@example.com' }, page)
      expect { FDB::Inbound.inbox(state) }.to raise_error(FDB::Errors::Oops)
      expect { FDB::MCPServer.call_tool('fdb_check_inbox', {}) }.to raise_error(FDB::Errors::Oops)
      expect(calls.size).to eq(2)
    end
  end
end
