# frozen_string_literal: true

require 'securerandom'

# Mail configuration, verified TLS and opt-in system credential storage.
RSpec.describe 'mail settings' do
  let(:profile) { state['profile'] }
  let(:mail_password) { SecureRandom.hex(16) }

  before do
    person
    FDB::Storage.save(state)
  end

  # Answers for Prompts.read_prompt, one per prompt; an exception class or object in the list is raised instead.
  def prompted(*answers)
    queue = answers.flatten
    allow(FDB::Prompts).to receive(:read_prompt) do |*_args, **_options|
      raise RuntimeError, 'no more questions were expected' if queue.empty?

      answer = queue.shift
      raise answer if answer.is_a?(Exception) || (answer.is_a?(Class) && answer <= Exception)

      answer
    end
  end

  # A stand-in for the mailbox, recording every call in order.
  def fake_mailbox
    calls = []
    box = Object.new
    box.define_singleton_method(:login) { |*args| calls << [:login, *args] }
    box.define_singleton_method(:select_readonly) do |folder|
      calls << [:select_readonly, folder]
      true
    end
    box.define_singleton_method(:search_since) do |day|
      calls << [:search_since, day]
      []
    end
    box.define_singleton_method(:fetch_headers) { |_numbers| [] }
    box.define_singleton_method(:fetch_message) { |_number| nil }
    box.define_singleton_method(:logout) { calls << [:logout] }
    [box, calls]
  end

  # A self-signed certificate file, for a trust file that is really there.
  def certificate_file(path)
    key = OpenSSL::PKey::EC.generate('prime256v1')
    certificate = OpenSSL::X509::Certificate.new
    certificate.version, certificate.serial = 2, 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse('/CN=bridge.example')
    certificate.public_key = key
    certificate.not_before, certificate.not_after = Time.now - 60, Time.now + 3600
    certificate.sign(key, OpenSSL::Digest.new('SHA256'))
    File.write(path, certificate.to_pem)
    path
  end

  it 'uses saved servers and separate passwords for Bridge setup, sending and reading' do
    keys = {}
    outgoing, incoming = SecureRandom.hex(16), SecureRandom.hex(16)
    allow(FDB::Vault).to receive(:access) do |settings, action = 'read', value = ''|
      key = FDB::Vault.account(settings)
      case action
      when 'save' then keys[key] = value
      when 'clear' then keys.delete(key) || raise(KeyError, key)
      else keys.fetch(key)
      end
    end
    output = output_of do
      prompted([''] * 7, outgoing, incoming)
      expect(FDB::CLI.main(%w[setup --mail bridge --remember])).to eq(0)
      expect(keys).not_to be_empty
      loaded = FDB::Storage.load
      FDB::Tracker.prepare(loaded, 1)
      seen = mail_server
      prompted(RuntimeError.new('nothing should be asked'))
      FDB::Commands.do_send(loaded)
      expect(seen['host']).to eq(['127.0.0.1', 1025])
      expect(seen['login']).to eq([profile['email'], outgoing])
      expect(seen['implicit']).to be(false)
      expect(seen['tls'].verify_mode).to eq(OpenSSL::SSL::VERIFY_PEER)
      box, calls = fake_mailbox
      connected = []
      allow(FDB::Inbound).to receive(:imap_factory).and_return(lambda do |host, port, implicit:, context:|
        connected << [host, port, implicit, context]
        box
      end)
      FDB::Commands.do_inbox(loaded)
      expect(connected.map { |c| c[0, 3] }).to eq([['127.0.0.1', 1143, false]])
      expect(connected[0][3].verify_mode).to eq(OpenSSL::SSL::VERIFY_PEER)
      expect(calls.select { |c| c[0] == :login }).to eq([[:login, profile['email'], incoming]])
      expect(calls.select { |c| c[0] == :select_readonly }).to eq([[:select_readonly, 'INBOX']])
    end
    %w[state.json state.bak mail.json].each do |name|
      data = File.read(File.join(folder, name), encoding: 'UTF-8') + output
      expect(data).not_to include(outgoing)
      expect(data).not_to include(incoming)
    end
    ENV['FDB_IMAP_HOST'] = 'elsewhere.example.com'
    expect { FDB::MailSettings.password(profile, 'IMAP') }.to raise_error(FDB::Errors::Oops)
    ENV.delete('FDB_IMAP_HOST')
    expect { FDB::MailSettings.password(profile.merge('email' => 'different@example.com'), 'SMTP') }.to raise_error(FDB::Errors::Oops)
    output_of { expect(FDB::CLI.main(%w[setup --mail clear])).to eq(0) }
    expect(keys).to eq({})
    expect(FDB::MailSettings.load(profile)).to eq({})
  end

  it 'leaves clear retryable on a locked keychain, and stops before connecting on an unreadable password' do
    settings = { 'email' => profile['email'], 'transport' => 'smtp', 'SMTP' => { 'server' => 'smtp.example.com' } }
    calls = []
    answer = nil
    allow(FDB::Vault).to receive(:access) do |*args|
      calls << args
      answer.is_a?(Exception) ? raise(answer) : answer
    end
    FDB::MailSettings.save(settings, 'sample')
    old = FDB::MailSettings.load
    allow(FDB::Outbound).to receive(:smtp_factory).and_return(->(*, **) { raise 'no connection should be made' })
    [nil, 'broken', '{}', '{"SMTP":""}'].each do |value|
      answer = value
      expect { FDB::Outbound.smtp_send(profile, []) }.to raise_error(FDB::Errors::Oops)
    end
    answer = FDB::Errors::Oops.new('locked')
    expect { FDB::MailSettings.save({}) }.to raise_error(FDB::Errors::Oops)
    expect(FDB::MailSettings.load).to eq(old)
    answer = nil
    FDB::MailSettings.save({})
    expect(calls.last).to eq([old, 'clear'])
    expect(FDB::MailSettings.load).to be_empty
  end

  it 'never falls back to direct mail on invalid settings' do
    [{ 'transport' => 'unknown' }, { 'transport' => 'graph' }, { 'transport' => 'smtp', 'SMTP' => 5 }].each do |settings|
      settings['email'] = profile['email']
      File.write(File.join(folder, 'mail.json'), JSON.generate(settings))
      expect { FDB::Tracker.send_all(state) }.to raise_error(FDB::Errors::Oops)
    end
  end

  it 'refuses folders and network paths as the trust file before saving' do
    expect(FDB::MailSettings).not_to receive(:context)
    [folder, '//files.example.invalid/share/ca.pem'].each do |path|
      prompted([''] * 6, path)
      expect { output_of { FDB::MailSettings.configure(profile, 'bridge', false) } }.to raise_error(FDB::Errors::Oops, /local PEM/)
      expect(FDB::MailSettings.load).to eq({})
    end
  end

  it 'checks the local certificate before saving' do
    certificate = File.join(folder, 'test.pem')
    File.write(certificate, 'test certificate')
    ENV['HOME'] = folder
    prompted([''] * 6, certificate)
    expect(FDB::MailSettings).to receive(:context).once
    output_of { FDB::MailSettings.configure(profile, 'bridge', false) }
    expect(FDB::MailSettings.load['ca']).to eq(File.realpath(certificate))
  end

  it 'takes a port for the sending server without saving it' do
    FDB::Tracker.prepare(state, 1)
    seen = mail_server
    prompted('127.0.0.1:1025', mail_password)
    output_of { FDB::Commands.do_send(state) }
    expect(seen['host']).to eq(['127.0.0.1', 1025])
    expect(FDB::MailSettings.load(profile)).to be_empty
  end

  it 'fails closed when the mailbox refuses STARTTLS or its certificate' do
    ENV['FDB_IMAP_HOST'] = '127.0.0.1:1143'
    ENV['FDB_IMAP_SECURITY'] = 'starttls'
    refused = Net::IMAP::NoResponseError.new(Struct.new(:data).new(Struct.new(:text).new('STARTTLS not available')))
    [refused, OpenSSL::SSL::SSLError.new('certificate verify failed')].each do |answer|
      calls = []
      imap = Object.new
      imap.define_singleton_method(:starttls) { |*| raise answer }
      imap.define_singleton_method(:login) { |*args| calls << [:login, *args] }
      imap.define_singleton_method(:disconnect) { calls << [:disconnect] }
      opened = []
      allow(Net::IMAP).to receive(:new) do |host, **options|
        opened << [host, options[:port], options[:ssl]]
        imap
      end
      expect { FDB::Inbound.inbox(state, mail_password) }.to raise_error(FDB::Errors::Oops) do |problem|
        expect(problem.message).to include(answer.is_a?(OpenSSL::SSL::SSLError) ? 'certificate' : 'STARTTLS')
      end
      expect(opened).to eq([['127.0.0.1', 1143, false]]), 'the connection starts plain and is upgraded before anything else'
      expect(calls).to eq([[:disconnect]]), 'no password was sent'
    end
  end

  it 'verifies custom TLS and refuses invalid settings' do
    ENV['FDB_SMTP_HOST'] = 'smtp.example.org:1025'
    ENV['FDB_IMAP_PORT'] = '1993'
    ENV['FDB_MAIL_CA_FILE'] = certificate_file(File.join(folder, 'local.crt'))
    options = FDB::MailSettings.endpoint(profile, 'IMAP')
    expect([options['host'], options['port'], options['implicit']]).to eq(['imap.example.org', 1993, true])
    context = FDB::MailSettings.context(options)
    expect(context.verify_mode).to eq(OpenSSL::SSL::VERIFY_PEER)
    connected = []
    connect = lambda do |host, port, implicit:, context:|
      connected << [host, port, implicit, context]
      :box
    end
    expect(FDB::Inbound.reach(connect, options['host'], options)).to eq(:box)
    expect(connected.map { |c| c[0, 3] }).to eq([['imap.example.org', 1993, true]])
    expect(connected[0][3].cert_store).to be_a(OpenSSL::X509::Store)
    expect { FDB::MailSettings.context(options.merge('ca' => File.join(folder, 'missing.crt'))) }.to raise_error(FDB::Errors::Oops, /certificate/)
    %w[FDB_SMTP_HOST FDB_IMAP_PORT FDB_MAIL_CA_FILE].each { |key| ENV.delete(key) }
    [%w[IMAP_PORT 0], %w[IMAP_PORT 65536], %w[IMAP_SECURITY plain], ['SMTP_HOST', 'user@example.com:25'],
     ['SMTP_HOST', 'localhost:'], ['SMTP_HOST', '127.0.0.1:bad'], %w[SMTP_SECURITY none]].each do |key, value|
      ENV['FDB_' + key] = value
      expect { FDB::MailSettings.endpoint(profile, key.split('_')[0]) }.to raise_error(FDB::Errors::Oops)
      ENV.delete('FDB_' + key)
    end
    expect(FDB::MailSettings.server('[::1]:1143', 'IMAP')).to eq(['::1', '1143'])
    expect(FDB::Outbound.explain(OpenSSL::SSL::SSLError.new('certificate verify failed'))).to include('Bridge')
  end

  it 'uses the keychain only by request, and never falls back to a file' do
    prompted([''] * 7, mail_password, '')
    allow(FDB::Vault).to receive(:access).and_raise(FDB::Errors::Oops, 'locked')
    expect { output_of { FDB::MailSettings.configure(profile, 'bridge', true) } }.to raise_error(FDB::Errors::Oops)
    expect(FDB::MailSettings.load(profile)).to be_empty
    settings = { 'email' => profile['email'], 'transport' => 'smtp', 'SMTP' => { 'server' => 'smtp.example.com' } }
    seen = mail_server
    allow(FDB::Vault).to receive(:access).and_return(JSON.generate({ 'SMTP' => mail_password }))
    allow(FDB::Roster).to receive(:load_brokers).and_return({ 'new' => 0 })
    FDB::MailSettings.save(settings, 'fake')
    expect(FDB::Tracker.routine(state, 1, send: true)['sent'].size).to eq(1)
    expect(seen['login'][1]).to eq(mail_password)
  end
end
