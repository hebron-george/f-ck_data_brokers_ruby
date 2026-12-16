# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'rbconfig'

# The ways the tool is started from outside the library keep working: the launcher in the repository folder, which
# README commands, MCP settings and schedules name, and FuckDataBrokers.main, for scripts that name the library.
RSpec.describe 'starting the tool' do
  launcher = File.expand_path('../fuck_data_brokers.rb', __dir__)

  # Run a fresh Ruby that sees nothing of this run: no RUBYOPT, no RUBYLIB, and no installed gems unless asked.
  def launch(*args, env: {}, gems: false, chdir: nil)
    clean = { 'RUBYOPT' => nil, 'RUBYLIB' => nil, 'BUNDLE_GEMFILE' => nil }.merge(env)
    options = chdir ? { chdir: chdir } : {}
    said, status = Open3.capture2e(clean, RbConfig.ruby, *(gems ? [] : ['--disable-gems']), *args.map(&:to_s), **options)
    [status.exitstatus, said]
  end

  def launcher_alone(launcher)
    alone = Dir.mktmpdir('alone', folder)
    FileUtils.cp(launcher, File.join(alone, 'fuck_data_brokers.rb'))
    File.join(alone, 'fuck_data_brokers.rb')
  end

  it 'runs the tool from the launcher in the repository folder' do
    code, said = launch(launcher, '--help', gems: true)
    expect(code).to eq(0), said
    expect(said).to include('usage: fuck_data_brokers')
    code, said = launch(launcher, 'status', gems: true)
    expect(code).to eq(0), said
    expect(said).to include('brokers_known')
  end

  it 'runs the command line from FuckDataBrokers.main' do
    shown = output_of { expect(FDB.main(['status'])).to eq(0) }
    expect(shown).to include('brokers_known')
  end

  it 'gives the library when the launcher is required in the repository folder' do
    code, said = launch('-e', 'require "./fuck_data_brokers"; puts FuckDataBrokers::VERSION + " " + FuckDataBrokers::Registry.bundled_list.exist?.to_s',
                        gems: true, chdir: File.dirname(launcher))
    expect([code, said.strip]).to eq([0, FDB::VERSION + ' true'])
  end

  it 'says what is missing when the launcher is alone, instead of a backtrace' do
    code, said = launch(launcher_alone(launcher), '--help')
    expect(said).not_to include('(LoadError)'), 'a person who downloaded one file gets a plain answer'
    expect(code).not_to eq(0)
    expect(said).to include('gem install fuck_data_brokers')
  end

  it 'runs an installed copy when the launcher is alone' do
    installed = Dir.mktmpdir('installed', folder)
    File.write(File.join(installed, 'fuck_data_brokers.rb'), "module FuckDataBrokers\n  def self.main(argv = nil)\n    puts 'the installed copy ran'\n  end\nend\n")
    code, said = launch(launcher_alone(launcher), '--help', env: { 'RUBYLIB' => installed })
    expect([code, said.strip]).to eq([0, 'the installed copy ran'])
  end
end
