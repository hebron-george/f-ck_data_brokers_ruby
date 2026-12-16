# frozen_string_literal: true

require 'open3'
require 'rbconfig'
require 'socket'

# Your record of what went out is kept safe: one run at a time, private, with a way back, and a server that stays up.
RSpec.describe 'safekeeping' do
  lib = File.expand_path('../lib', __dir__)

  # A second copy of the tool, started while this one is at work. FDB_HOME is inherited from the example, and so are the
  # lists set aside for it: with the shipped ones the copy would find its list out of date and go to fetch a registry.
  setup = 'include FuckDataBrokers; Registry.apps_list = Pathname(ENV["FDB_HOME"]).join("no-platforms.json"); ' \
          'Registry.more_list = Pathname(ENV["FDB_HOME"]).join("no-more.json"); '
  define_method(:another_run) do |code|
    out, err, status = Open3.capture3({ 'RUBYOPT' => nil }, RbConfig.ruby, '-I', lib, '-r', 'fuck_data_brokers', '-e', setup + code)
    [status.exitstatus, out, err]
  end

  it 'never writes through an existing link' do
    person
    original = home.join('unrelated.txt')
    original.binwrite('keep me')
    FDB::Storage.save(state)
    before = home.join('state.json').binread
    [home.join('state.tmp'), home.join('state.bak'), FDB::Storage.outbox('send.html'), FDB::Storage.outbox('req-12345678-request.eml')].each do |path|
      File.link(original, path)
    end
    FDB::Storage.save(state)
    FDB::Pages.write_send_page(state)
    FDB::Outbound.write_draft(state['profile'], 'broker@example.com', 'Subject', 'Body', 'req-12345678', 'request')
    expect(original.binread).to eq('keep me')
    expect(home.join('state.bak').binread).to eq(before)
    expect(FDB::Storage.load['profile']).to eq(state['profile'])
  end

  it 'lets no two profiles share a linked state or lock' do
    other = home.join('other.json')
    other.binwrite('{"profile": null}')
    File.link(other, home.join('state.json'))
    File.link(other, home.join('state.lock'))
    expect { FDB::Storage.load }.to raise_error(FDB::Errors::Oops)
    expect { FDB::Storage.save(state) }.to raise_error(FDB::Errors::Oops)
    expect { FDB::Storage.one_at_a_time { raise 'A linked lock must stop the run' } }.to raise_error(FDB::Errors::Oops)
    expect(other.binread).to eq('{"profile": null}')
  end

  it 'keeps private folders from redirecting writes' do
    person
    other = home.join('other')
    other.mkdir
    File.symlink(other, home.join('outbox'))
    expect { FDB::Pages.write_send_page(state) }.to raise_error(FDB::Errors::Oops)
    expect(other.children).to eq([])
  end

  it 'keeps the mode of a chosen folder, which must be safe to write in', unless: Gem.win_platform? do
    chosen = home.join('chosen')
    chosen.mkdir
    ENV['FDB_HOME'] = chosen.to_s
    chosen.chmod(0o750)
    FDB::Storage.save(state)
    expect(chosen.stat.mode & 0o7777).to eq(0o750)
    chosen.chmod(0o770)
    expect { FDB::Storage.load }.to raise_error(FDB::Errors::Oops)
    expect(chosen.stat.mode & 0o7777).to eq(0o770)
  end

  it 'gives a draft one portable filename' do
    ['../letter.eml', '..\\letter.eml', 'C:letter.eml', '/letter.eml', 'draft.eml:other', 'a' * 200 + '.eml'].each do |name|
      expect { FDB::Storage.outbox(name) }.to raise_error(FDB::Errors::Oops), name
    end
    expect(FDB::Storage.outbox('req-12345678-answer-need_id.eml').dirname).to eq(Pathname(File.realpath(folder)).join('outbox'))
  end

  it 'keeps the profile inside the chosen folder' do
    ENV['FDB_HOME'] = File.join(folder, 'profile', '..', 'other') # Pathname#join would tidy the .. away
    expect { FDB::Storage.home }.to raise_error(FDB::Errors::Oops, /FDB_HOME/)
    expect(home.join('other')).not_to exist
  end

  it 'refuses a profile link before any records are made' do
    other = home.join('different profile')
    other.mkdir
    link = home.join('profile')
    File.symlink(other, link)
    ENV['FDB_HOME'] = link.to_s
    expect { FDB::Storage.save(state) }.to raise_error(FDB::Errors::Oops)
    expect(other.children).to eq([])
  end

  it 'leaves the previous record and no temporary file when a replace fails' do
    FDB::Storage.save(state)
    person
    before = home.join('state.json').binread
    allow(File).to receive(:rename).and_raise(Errno::EACCES)
    expect { FDB::Storage.save(state) }.to raise_error(Errno::EACCES)
    expect(home.join('state.json').binread).to eq(before)
    expect(home.children).to eq([home.join('state.json')])
  end

  it 'never lets two runs at once save over each other' do
    person
    letter = FDB::Tracker.prepare(state, 1)[0]
    FDB::Storage.save(state)
    FDB::Storage.one_at_a_time do # this run is in the middle of sending
      code, out, err = another_run('Storage.lock_wait = 0; exit(FuckDataBrokers.main(%w[sent all]))')
      expect(code).to eq(1), out + err
      expect(out).to include('Another run of this tool is still working')
      expect(out + err).not_to include('(Errno'), 'a plain answer, never a backtrace'
      expect(FDB::Storage.load['requests'][letter['ref']]['state']).to eq('draft'), 'the run that had to wait changed nothing'
      FDB::Storage.one_at_a_time { nil } # the run that holds it is never locked out by itself
    end
    code, out, err = another_run('Storage.lock_wait = 0; exit(FuckDataBrokers.main(%w[sent all]))')
    expect(code).to eq(0), out + err
    expect(FDB::Storage.load['requests'][letter['ref']]['state']).to eq('sent'), 'once the first run is done the next one goes ahead'
  end

  it 'does not let a run that died block the next' do
    code, = another_run('Storage.one_at_a_time { exit!(3) }')
    expect(code).to eq(3)
    FDB::Storage.one_at_a_time(wait: 0) { nil }
  end

  it 'works as it always did in a folder with no locks' do
    allow_any_instance_of(File).to receive(:flock).and_raise(Errno::ENOLCK) # some network drives: the run goes ahead, as it did before there was a lock
    FDB::Storage.one_at_a_time(wait: 0) { FDB::Storage.save(state) }
    allow(File).to receive(:open).and_call_original
    allow(File).to receive(:open).with(satisfy { |path| path.to_s.end_with?('state.lock') }, 'a+').and_raise(Errno::EACCES, 'read-only')
    FDB::Storage.one_at_a_time(wait: 0) { expect(FDB::Tracker.status(FDB::Storage.load)['requests']).to eq(0) }
  end

  it 'does not let a mail server that never answers hold the next run up' do
    silent = TCPServer.new('127.0.0.1', 0)
    stub_const('FuckDataBrokers::Inbound::MAILBOX_WAIT', 1)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect { FDB::Inbound.reach(nil, '127.0.0.1', { 'port' => silent.addr[1], 'implicit' => true }) }.to raise_error do |problem|
      expect(problem).to be_a(Timeout::Error).or be_a(SystemCallError).or be_a(IOError)
    end
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 30
  ensure
    silent&.close
  end

  it 'makes an AI wait its turn too' do
    inner = 'require "fuck_data_brokers"; FuckDataBrokers::Storage.lock_wait = 0; ' \
            'puts FuckDataBrokers::MCPServer.mcp_line(ARGV[0])["result"]["content"][0]["text"]'
    request = '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"fdb_status"}}'
    _, out, err = another_run('Storage.lock_wait = 0; Storage.one_at_a_time { require "open3"; ' \
                              "said, _ = Open3.capture2e(RbConfig.ruby, '-I', #{lib.inspect}, '-e', #{inner.inspect}, #{request.inspect}); puts said }")
    expect(out).to include('Another run of this tool is still working'), err
  end

  it 'keeps your letters from other accounts on the computer', unless: Gem.win_platform? do
    made = home.join('made-by-the-tool')
    ENV['FDB_HOME'] = made.to_s
    self.state = FDB::Storage.load
    person
    FDB::Tracker.prepare(state, 1)
    FDB::Storage.save(state)
    FDB::Storage.save(state)
    mode = ->(path) { format('%o', path.stat.mode & 0o777) }
    expect(mode.call(made)).to eq('700'), 'a home folder the tool made is closed to everyone else'
    expect(mode.call(made.join('outbox'))).to eq('700'), 'the letters and pages carry your name, email and city'
    expect(%w[state.json state.bak].map { |name| mode.call(made.join(name)) }.uniq).to eq(['600'])
  end

  it 'keeps the state from before the last save' do
    person
    FDB::Storage.save(state)
    first = home.join('state.json').binread
    FDB::Tracker.prepare(state, 1)
    FDB::Storage.save(state)
    expect(home.join('state.bak').binread).to eq(first)
    expect(home.join('state.json').binread).not_to eq(first)
  end

  it 'never makes a damaged state file a backtrace, and never throws it away' do
    sent_request
    FDB::Storage.save(state)
    FDB::Storage.save(state)
    ['{"profile": ', '', '[1, 2]', "\xff\xfe\x00".b].each do |damage|
      home.join('state.json').binwrite(damage)
      output_of do
        FDB::CLI.main(['status'])
        FDB::Storage.load
      rescue FDB::Errors::Oops
        nil # said in plain words: fine
      end
      kept = home.children.select(&:file?).map(&:binread)
      expect(kept.include?(damage.b) || damage.empty?).to be(true), 'the damaged file is still there for the person to look at'
      expect(kept.any? { |data| data.include?('Avery Exampleton') }).to be(true), 'and the good copy from before is still there'
      FDB::Storage.save(state)
      FDB::Storage.save(state)
    end
  end

  it 'still loads a state file from before a key existed' do
    home.join('state.json').write('{"profile": null}')
    expect(FDB::Tracker.status(FDB::Storage.load)['requests']).to eq(0)
  end

  it 'keeps the MCP server up whatever a client sends' do
    ping, note = { 'jsonrpc' => '2.0', 'id' => 7, 'method' => 'ping' }, { 'jsonrpc' => '2.0', 'method' => 'notifications/initialized' }
    expect(FDB::MCPServer.mcp_line('{not json')['error']['code']).to eq(-32_700)
    ['[]', '"x"', '5', 'null', '[5]'].each do |odd|
      answer = FDB::MCPServer.mcp_line(odd)
      expect((odd == '[5]' ? answer[0] : answer)['error']['code']).to eq(-32_600), odd
    end
    expect(FDB::MCPServer.mcp_line(JSON.generate([ping, note, ping.merge('id' => 8)]))).to eq([{ 'jsonrpc' => '2.0', 'id' => 7, 'result' => {} }, { 'jsonrpc' => '2.0', 'id' => 8, 'result' => {} }])
    expect(FDB::MCPServer.mcp_line(JSON.generate([note]))).to be_nil, 'several notifications together need no answer'
    expect(FDB::MCPServer.mcp_line(JSON.generate(note))).to be_nil
    expect(FDB::MCPServer.mcp_line('{"jsonrpc":"2.0","id":1,"method":"initialize","params":"x"}')['error']['code']).to eq(-32_603)
  end

  it 'reads a long reply with no full stops as fast as any other' do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect(FDB::Replies.classify('thank you for contacting us ' + 'name address city phone, ' * 12_000)).to eq('received')
    expect(FDB::Replies.classify('we are unable to verify your request ' + 'row of a table ' * 20_000)).to eq('refused')
    expect(FDB::Replies.classify('if we are unable to verify it, we will write, ' + 'and so on ' * 20_000 + 'it is still pending')).to eq('received')
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 20, 'it used to take minutes: every letter looked ahead to the end of the reply'
    # The fast way sets aside exactly what the patterns do: a warning about a missing answer first, then the rest.
    ['it has not been processed yet. we cannot process it; sorry', 'if we are unable to verify it, we will write, and it is pending, ok',
     'we need an additional 45 days, once done, we write. cannot be deleted', 'pending', '', 'when ready; yet, if so, under review! after that, nothing',
     'we decline, as it is exempt, and being processed, until then, no. once pending, yet',
     'reply soon. if you do not, we cannot complete it, and it is pending. without your reply, no; it was closed without a reply, yet'].each do |said|
      expected = said.gsub(FDB::Util.re(FDB::Replies::IF_NO_ANSWER), ' ').gsub(FDB::Util.re(FDB::Replies::SET_ASIDE['refused']), ' ')
      expect(FDB::Replies.set_aside('refused', said)).to eq(expected), said
    end
  end
end
