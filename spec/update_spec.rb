# frozen_string_literal: true

# update and --version: say which copy this is and how to get the newest, and never change the tool's own files.
RSpec.describe 'update' do
  # A stand-in for RubyGems: records each request and answers with this newest version, or fails as told.
  def rubygems_says(version, fails: nil)
    asked = []
    allow(FDB::Commands).to receive(:fetcher).and_return(lambda do |url, headers, _limit|
      asked << [url, headers]
      raise fails if fails

      JSON.generate({ 'version' => version })
    end)
    asked
  end

  def run_update(way, latest = '1.0.0.post202612081119')
    allow(FDB::Commands).to receive(:how_installed).and_return(way)
    asked = rubygems_says(latest)
    code = nil
    shown = output_of { code = FDB::CLI.main(['update']) }
    [code, shown, asked]
  end

  it 'gives each way of installing its own line' do
    Dir.mktmpdir do |folder|
      layout = lambda do |*parts, git: false|
        top = Pathname(folder).join(*parts)
        top.join('lib', 'fuck_data_brokers').mkpath
        top.join('fuck_data_brokers.rb').write('')
        top.join('.git').mkpath if git
        top.join('lib', 'fuck_data_brokers')
      end
      expect(FDB::Commands.how_installed(layout.call('zip'))[0]).to eq('download')
      expect(FDB::Commands.how_installed(layout.call('clone', git: true))).to eq(['git', 'git -C "' + File.join(folder, 'clone') + '" pull'])
      expect(FDB::Commands.how_installed(layout.call('Cellar', 'fuck-data-brokers', 'libexec'))[0]).to eq('homebrew')
      installed = Pathname(folder).join('gems', 'fuck_data_brokers-1.0.0', 'lib', 'fuck_data_brokers')
      expect(FDB::Commands.how_installed(installed)).to eq(['gem', 'gem update fuck_data_brokers'])
    end
  end

  it 'names a newer release with the line that gets it' do
    code, shown, asked = run_update(['gem', 'gem update fuck_data_brokers'], FDB::VERSION + '.post209912312359')
    expect(code).to eq(0)
    expect(shown).to include('RubyGems has a newer one, ' + FDB::VERSION + '.post209912312359')
    expect(shown).to include('    gem update fuck_data_brokers')
    expect(shown).to include('stay where they are')
    expect(asked[0][0]).to eq(FDB::Commands::RUBYGEMS)
    expect(asked[0][1]['User-Agent']).to include('fuck_data_brokers/')
    expect(shown).not_to include('Homebrew')
    shown = run_update(['homebrew', 'brew upgrade fuck-data-brokers'], FDB::VERSION + '.post209912312359')[1]
    expect(shown).to include("    brew upgrade fuck-data-brokers\nHomebrew's copy follows RubyGems once a day")
  end

  it 'says so when this is the newest' do
    code, shown, = run_update(['gem', 'gem update fuck_data_brokers'], FDB::VERSION)
    expect(code).to eq(0)
    expect(shown).to include('the newest on RubyGems')
    expect(shown).not_to include('gem update')
  end

  it 'follows the order releases are numbered in' do
    expect(FDB::Commands.newer('1.0.0', '1.0.0.post202612081119')).to be(true)
    expect(FDB::Commands.newer('1.0.0.post202612081119', '1.0.0.post202612090029')).to be(true)
    expect(FDB::Commands.newer('1.0.0.post209912312359', '1.0.1')).to be(true)
    expect(FDB::Commands.newer('1.0.0.post202612090029', '1.0.0.post202612090019')).to be(false), "the registry's answer lagging behind is not newer"
    expect(FDB::Commands.newer('1.0.1', '1.0.0.post209912312359')).to be(false)
    expect(FDB::Commands.newer('1.0.0', '1.0.0')).to be(false)
    expect(FDB::Commands.newer('1.0', '1.0.0')).to be(false)
    expect(FDB::Commands.newer('1.0.0', '1.1.0rc1')).to be(true), 'a number this project never makes: different is mentioned'
    shown = run_update(['gem', 'gem update fuck_data_brokers'], '0.9.0')[1]
    expect(shown).to include('the newest on RubyGems')
    expect(shown).not_to include('gem update')
  end

  it 'asks nobody for a copy from the repository' do
    code, shown, asked = run_update(['download', 'gem install fuck_data_brokers'])
    expect(code).to eq(0)
    expect(asked).to be_empty
    expect(shown).to include('do not record when they were made')
    expect(shown).to include('    gem install fuck_data_brokers')
    _, shown, asked = run_update(['git', 'git -C "x" pull'])
    expect(asked).to be_empty
    expect(shown).to include('one pull away')
  end

  it 'says plainly when there is no connection' do
    allow(FDB::Commands).to receive(:how_installed).and_return(['gem', 'gem update fuck_data_brokers'])
    rubygems_says(nil, fails: Errno::EHOSTUNREACH.new('no route'))
    shown = output_of { expect(FDB::CLI.main(['update'])).to eq(1) }
    expect(shown).to include('Could not ask RubyGems for the newest version (No route to host - no route). Nothing was changed.')
    rubygems_says(nil, fails: EOFError.new('end of file reached'))
    shown = output_of { expect(FDB::CLI.main(['update'])).to eq(1) }
    expect(shown).to include('Could not ask RubyGems for the newest version')
  end

  it 'never writes anything' do
    before = Dir.glob(File.join(folder, '**', '*')).sort
    run_update(['gem', 'gem update fuck_data_brokers'], FDB::VERSION + '.post209912312359')
    expect(Dir.glob(File.join(folder, '**', '*')).sort).to eq(before), 'no state file, no folder, nothing'
  end

  it 'answers --version and the menu item' do
    before, $stdout = $stdout, StringIO.new
    expect { FDB::CLI.main(['--version']) }.to raise_error(SystemExit) { |ended| expect(ended.status).to eq(0) }
    expect($stdout.string).to start_with('fuck_data_brokers ' + FDB::VERSION)
    $stdout = before
    number = (FDB::Menu::MENU.map(&:first).index('update') + 1).to_s
    allow(FDB::Commands).to receive(:how_installed).and_return(['gem', 'gem update fuck_data_brokers'])
    rubygems_says(FDB::VERSION)
    answers = [number]
    allow(FDB::Prompts).to receive(:read_prompt) { answers.empty? ? raise(EOFError) : answers.shift }
    expect(FDB::Storage).not_to receive(:load)
    expect(output_of { FDB::Menu.menu }).to include('the newest on RubyGems')
  ensure
    $stdout = before
  end
end
