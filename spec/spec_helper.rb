# frozen_string_literal: true

# Everything runs in a temporary folder with made-up people and brokers. Nothing is sent and nothing is downloaded.
# Run from the repository folder with:  rspec

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'fuck_data_brokers'
require 'json'
require 'pathname'
require 'stringio'
require 'tmpdir'

FDB = FuckDataBrokers

# Shared by the specs: a made-up registry, a temporary home for every example, and a stand-in mail server.
module FdbSupport
  REGISTRY = "﻿Broker ID,Data broker name:,\"Doing Business As (DBA)\n if applicable:\",Data broker primary website:," \
             'Data broker primary contact email address:,Data broker country:,' \
             "Data broker's primary website that contains details on how consumers can exercise their CA Consumer Privacy rights:\n" +
             (1..30).map { |n| "#{n},Example Broker #{n},,https://broker#{n}.example.com,Privacy@Broker#{n}.example.com,US,https://broker#{n}.example.com/privacy\n" }.join +
             "x,Not A Row,,,,,\n"

  CLEARED = %w[FDB_SMTP_HOST FDB_SMTP_PORT FDB_SMTP_SSL FDB_SMTP_PASS FDB_SMTP_USER FDB_IMAP_HOST FDB_IMAP_FOLDERS
               FDB_SMTP_SECURITY FDB_IMAP_PORT FDB_IMAP_SECURITY FDB_IMAP_SSL FDB_IMAP_USER FDB_IMAP_PASS FDB_MAIL_CA_FILE FDB_SIMPLELOGIN_API_KEY
               FDB_GRAPH_ACCESS_TOKEN FDB_GMAIL_ACCESS_TOKEN FDB_GMAIL_CLIENT_SECRET].freeze

  attr_reader :folder
  attr_accessor :state

  def person(place = 'california')
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', place)
    FDB::Roster.import_registry(state, REGISTRY)
  end

  def sent_request(place = 'california')
    person(place)
    request = FDB::Tracker.prepare(state, 1)[0]
    FDB::Tracker.mark_sent(state, [request['ref']])
    request
  end

  # A stand-in for the mail provider: records what the tool does with it and sends nothing anywhere.
  def mail_server(fail_after: nil, refuse: [])
    seen = { 'messages' => [], 'tls' => nil, 'login' => nil, 'host' => nil, 'implicit' => false, 'closed' => false }
    server = Object.new
    server.define_singleton_method(:login) { |user, password| seen['login'] = [user, password] }
    server.define_singleton_method(:close) { seen['closed'] = true }
    server.define_singleton_method(:send_message) do |message|
      raise FDB::Outbound::SMTPServerDisconnected, 'connection lost' if fail_after && seen['messages'].size >= fail_after
      if refuse.include?(message['To']) # what a server says at RCPT TO for an address it knows does not exist
        raise FDB::Outbound::SMTPRecipientsRefused.new({ message['To'] => [550, '5.1.1 The email account that you tried to reach does not exist'] })
      end

      seen['messages'] << message
      {}
    end
    allow(FDB::Outbound).to receive(:smtp_factory).and_return(lambda do |host, port, implicit:, context:|
      seen['host'], seen['tls'], seen['implicit'] = [host, port], context, implicit
      server
    end)
    allow(FDB::Outbound).to receive(:pause).and_return(->(_seconds) {})
    seen
  end

  # What the block printed.
  def output_of
    before = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = before
  end

  # Answers typed at the prompts, one per prompt; when they run out, the input ends.
  def typing(*answers, prompts: nil)
    queue = answers.flatten
    reader = lambda do |prompt = '', **|
      prompts&.push(prompt)
      raise EOFError if queue.empty?

      answer = queue.shift
      raise answer if answer.is_a?(Exception) || (answer.is_a?(Class) && answer <= Exception)

      answer
    end
    allow(FDB::Prompts).to receive(:input) { |prompt = ''| reader.call(prompt) }
    allow(FDB::Prompts).to receive(:getpass) { |prompt = ''| reader.call(prompt) }
    allow(FDB::Prompts).to receive(:interactive?).and_return(false)
    queue
  end

  def home
    Pathname(folder)
  end
end

RSpec.configure do |config|
  config.include FdbSupport
  # Nothing is downloaded: a registry is out of reach, as on a computer with no connection, unless an example says otherwise.
  config.before { allow(FDB::Registry).to receive(:fetch).and_raise(SocketError, 'no network in the specs') }
  config.disable_monkey_patching!
  config.order = :defined
  config.expect_with(:rspec) { |c| c.max_formatted_output_length = 2000 }

  config.around do |example|
    environment = ENV.to_h
    lists = [FDB::Registry.apps_list, FDB::Registry.more_list, FDB::Registry.bundled_list]
    Dir.mktmpdir('fdb-spec') do |directory|
      @folder = directory
      ENV['FDB_HOME'] = directory
      FdbSupport::CLEARED.each { |key| ENV.delete(key) }
      # The specs build their own lists; the platform file shipped with the tool is used only by the specs that say so.
      FDB::Registry.apps_list = Pathname(directory).join('no-platforms.json')
      FDB::Registry.more_list = Pathname(directory).join('no-more.json')
      @state = FDB::Storage.load
      example.run
    ensure
      FDB::Registry.apps_list, FDB::Registry.more_list, FDB::Registry.bundled_list = lists
      ENV.replace(environment)
    end
  end
end
