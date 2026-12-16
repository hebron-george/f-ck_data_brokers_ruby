# frozen_string_literal: true

require 'digest'

# password: is a password in a known leak? Only five characters of its SHA-1 fingerprint leave the computer, and the
# password itself is never shown, kept or offered to an AI.
RSpec.describe 'password' do
  password = 'correct horse battery staple'
  fingerprint = Digest::SHA1.hexdigest(password).upcase # the service's lookup format
  padding = "0123456789ABCDEF0123456789ABCDEF012:0\r\n" + "FEDCBA9876543210FEDCBA9876543210FED:7\r\n"

  def service_says(body = nil, fails: nil)
    asked = []
    allow(FDB::Commands).to receive(:fetcher).and_return(lambda do |url, headers, _limit|
      asked << [url, headers]
      raise fails if fails

      body.b
    end)
    asked
  end

  define_method(:check) do |body, typed = password|
    asked = service_says(body)
    prompted = []
    allow(FDB::Prompts).to receive(:read_prompt) do |prompt, secret: false|
      prompted << [prompt, secret]
      typed
    end
    code = nil
    shown = output_of { code = FDB::CLI.main(['password']) }
    [code, shown, asked, prompted]
  end

  it 'counts a leaked password and lets only five characters leave' do
    code, shown, asked, prompted = check(padding + fingerprint[5..] + ":3861493\r\n")
    expect(code).to eq(0)
    expect(shown).to include(FDB::Commands.verdict(3_861_493))
    url, headers = asked[0]
    expect(url).to eq(FDB::Commands::PWNED_RANGE + fingerprint[0, 5])
    expect(headers['Add-Padding']).to eq('true')
    expect(url).not_to include(fingerprint[5..])
    expect(prompted[0][1]).to be(true), 'typed without being shown'
    expect(shown).not_to include(password)
  end

  it 'never saw a password only padding matches' do
    expect(check(padding)[1].strip.lines.last).to eq(FDB::Commands.verdict(0))
    service_says(padding + fingerprint[5..] + ":0\r\n") # padding can never be the real one, but 0 still means 0
    expect(FDB::Commands.times_leaked(password)).to eq(0)
  end

  it 'decides nothing on an answer that is not a fingerprint list' do
    ['<html>Sign in to the airport wifi</html>', ''].each do |body|
      code, shown, = check(body)
      expect(code).to eq(1)
      expect(shown).to include('Nothing was decided')
      expect(shown).not_to include(FDB::Commands.verdict(0))
    end
  end

  it 'says plainly when there is no connection' do
    service_says(fails: Errno::EHOSTUNREACH.new('no route to host'))
    allow(FDB::Prompts).to receive(:read_prompt).and_return(password)
    shown = output_of { expect(FDB::CLI.main(['password'])).to eq(1) }
    expect(shown).to include('Could not ask Have I Been Pwned (No route to host - no route to host)')
  end

  it 'checks and sends nothing on Enter' do
    code, shown, asked, = check(padding, '')
    expect(code).to eq(0)
    expect(asked).to be_empty
    expect(shown).to include('Nothing checked.')
  end

  it 'writes nothing, and no AI tool takes a password' do
    before = Dir.glob(File.join(folder, '**', '*')).sort
    check(padding + fingerprint[5..] + ":12\r\n")
    expect(Dir.glob(File.join(folder, '**', '*')).sort).to eq(before)
    expect(FDB::MCPServer::TOOLS.select { |tool| tool[0].include?('password') }).to be_empty
  end

  it 'holds no state in the menu item' do
    number = (FDB::Menu::MENU.map(&:first).index('password') + 1).to_s
    service_says(padding)
    answers = [number, password]
    allow(FDB::Prompts).to receive(:read_prompt) { answers.empty? ? raise(EOFError) : answers.shift }
    expect(FDB::Storage).not_to receive(:load)
    expect(output_of { FDB::Menu.menu }).to include(FDB::Commands.verdict(0))
  end
end
