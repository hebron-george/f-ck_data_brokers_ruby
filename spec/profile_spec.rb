# frozen_string_literal: true

# Who you are and where you live: the details a letter carries and the setup that asks for them.
RSpec.describe 'your details' do
  # One tool call the way an AI makes it: the state is read from and saved to disk, as in real use.
  def mcp_call(tool, **args)
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call', 'params' => { 'name' => tool, 'arguments' => args.transform_keys(&:to_s) } })['result']
    [JSON.parse(result['content'][0]['text']), result['isError']]
  end

  it 'rejects nonsense and keeps only the minimum' do
    [['  ', 'avery@example.com', 'california'], [nil, 'avery@example.com', 'other'], ['-', 'avery@example.com', 'other'], ['42', 'avery@example.com', 'other'],
     ['Avery Exampleton', 'nope', 'california'], ['Avery Exampleton', 'avery@example.com', 'mars']].each do |name, email, place|
      expect { FDB::Person.set_profile(state, name, email, '', '', '', place) }.to raise_error(FDB::Errors::Oops)
    end
    profile = FDB::Person.set_profile(state, '  Avery   Exampleton ', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california')
    expect(profile['name']).to eq('Avery Exampleton')
    expect(profile.keys.sort).to eq(%w[city country email name place region]), 'no street, birthday or ID is ever stored'
    expect { FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'california', 'nope') }.to raise_error(FDB::Errors::Oops)
    expect { FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'california', 'avery@example.com') }.to raise_error(FDB::Errors::Oops)
    both = FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california', 'avery.other@example.com')
    expect(both['email2']).to eq('avery.other@example.com')
    expect(FDB::Templates.details(both).join("\n")).to include('Other email address: avery.other@example.com')
    expect(FDB::Person.own_emails(both)).to eq(['avery@example.com', 'avery.other@example.com'])
    cleared = FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california', '')
    expect(cleared).not_to have_key('email2')
  end

  it 'brings new details to every letter that has not gone out' do
    # Issue #52: someone moving to a new mailbox had hundreds of letters already written with the old one.
    person
    first = FDB::Tracker.prepare(state, 3)
    FDB::Tracker.mark_sent(state, [first[0]['ref']])
    gone = state['requests'][first[0]['ref']].dup
    FDB::Storage.save(state)
    result, = mcp_call('fdb_setup', name: 'Avery Exampleton', email: 'avery.new@example.net', email2: 'avery@example.com', city: 'Newtown', place: 'california')
    self.state = FDB::Storage.load
    expect(result['rewritten'].sort).to eq(first[1..].map { |r| r['ref'] }.sort)
    result['rewritten'].each do |ref|
      request = state['requests'][ref]
      expect(request['body']).to include('Email address: avery.new@example.net')
      expect(request['body']).to include('Other email address: avery@example.com')
      expect(request['body']).not_to include('Sampleville')
      expect(File.read(request['draft'], encoding: 'UTF-8')).to include('avery.new@example.net'), 'the .eml draft too'
    end
    expect(state['requests'][first[0]['ref']]['body']).to eq(gone['body']), 'a letter that went out is history'
    again, = mcp_call('fdb_setup', name: 'Avery Exampleton', email: 'avery.new@example.net', email2: 'avery@example.com', city: 'Newtown', place: 'california')
    expect(again['rewritten']).to eq([]), 'the same details change nothing'
  end

  it 'gives new details to the form waiting after a bounce, but keeps the history of a form after a sent letter' do
    person
    bounced, answered = FDB::Tracker.prepare(state, 2)
    bounced.merge!('state' => 'form', 'via' => 'form', 'body' => FDB::Templates.form_text(state['profile'], bounced['law'], bounced['ref']))
    FDB::Tracker.mark_sent(state, [answered['ref']])
    answered.merge!('state' => 'form', 'via' => 'form', 'body' => FDB::Templates.form_text(state['profile'], answered['law'], answered['ref']))
    kept = answered['body']
    FDB::Storage.save(state)
    result, = mcp_call('fdb_setup', name: 'Avery Q. Exampleton', email: 'avery@example.com', place: 'california')
    expect(result['rewritten']).to eq([bounced['ref']])
    self.state = FDB::Storage.load
    expect(state['requests'][bounced['ref']]['body']).to include('Avery Q. Exampleton'), 'a form text carries the name'
    expect(state['requests'][answered['ref']]['body']).to eq(kept)
  end

  it 'rewrites waiting letters under the new law after a move, and drops brokers that hold no one there' do
    person
    made = FDB::Tracker.prepare(state, 2)
    local = made[1]['broker']
    state['brokers'][local]['only'] = ['california']
    FDB::Storage.save(state)
    mcp_call('fdb_setup', name: 'Avery Exampleton', email: 'avery@example.com', place: 'uk')
    self.state = FDB::Storage.load
    request = state['requests'][made[0]['ref']]
    expect(request['law']).to eq(FDB::Person.law_of(state))
    expect(request['body']).to include(FDB::Laws::LAW_TEXT[request['law']])
    expect(state['requests']).not_to have_key(made[1]['ref']), 'a draft to a California-only broker is dropped once you live elsewhere'
  end

  it 'takes legal names written without spaces' do
    %w[Avery 示例].each do |name|
      profile = FDB::Person.set_profile(state, name, 'person@example.com', '', '', '', 'other')
      expect(profile['name']).to eq(name)
      expect(FDB::Templates.details(profile)).to include('  Full legal name: ' + name)
    end
  end

  it 'lists beyond brokers only steps for where the person lives, each with its official page' do
    seen = []
    FDB::Laws::PLACES.each_key do |place|
      FDB::Person.set_profile(state, 'Sample Person', 'sample@example.com', 'Town', '', '', place)
      steps = FDB::Person.more(state)
      seen |= steps
      expect(steps.all? { |step| step.include?('https://') }).to be(true), place
      expected = FDB::Laws::US_PLACES.include?(place) || %w[canada_other quebec eu uk australia new_zealand india turkey south_korea singapore hong_kong taiwan].include?(place)
      expect(steps.any?).to eq(expected), place
    end
    expect(seen.size).to eq(FDB::Person::MORE.size)
    expect(FDB::Person::MORE.all? { |places, _| places.all? { |place| FDB::Laws::PLACES.key?(place) } }).to be(true)
    FDB::Person.set_profile(state, 'Sample Person', 'sample@example.com', 'Town', '', '', 'uk')
    expect(FDB::Person.more(state).all? { |step| !step.include?('Do Not Call') && !step.downcase.include?('credit') }).to be(true)
  end

  it 'keeps location optional and the jurisdiction explicit in international setup' do
    [['U.K.', 'County or local area', 'Norfolk'], ['Canada', 'Province or territory', 'Québec'], ['Australia', 'State or territory', 'Victoria'],
     %w[日本 Prefecture 東京都], ['Singapore', 'County, province, state or other region', '']].each do |country, region_label, region|
      fresh = {}
      prompts = []
      typing('Example Person', 'tester@example.org', '', '', country, '', region, 'other', prompts: prompts)
      output_of { FDB::Commands.do_setup(fresh) }
      expect(prompts.any? { |prompt| prompt.include?(region_label + ' (optional)') }).to be(true), country
      profile = fresh['profile']
      expect([profile['country'], profile['region'], profile['place']]).to eq([country, region, 'other'])
      typing('', '', '', '', '-', '-', '-', '', prompts: prompts)
      output_of { FDB::Commands.do_setup(fresh) }
      expect(FDB::Templates.where(fresh['profile'])).to eq('')
    end
  end

  it 'asks again when someone says they live everywhere' do
    typing('Avery Exampleton', 'avery@example.com', '', '', '', '', '', 'everywhere', 'the moon', (FDB::Laws::PLACES.keys.index('canada_other') + 1).to_s)
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(state['profile']['place']).to eq('canada_other')
    expect(state['profile']['name']).to eq('Avery Exampleton'), 'nothing they typed was thrown away'
    expect(shown).to include('Pick one number from the list')
    # A missing name on a fresh profile keeps the other answers and asks again.
    state['profile'] = nil
    typing('', 'avery@example.com', '', '', '', '', '', (FDB::Laws::PLACES.keys.index('other') + 1).to_s, 'Avery Exampleton', '', '', '', '', '', '', '')
    output_of { FDB::Commands.do_setup(state) }
    expect([state['profile']['name'], state['profile']['place']]).to eq(['Avery Exampleton', 'other'])
  end

  it "tells a Californian about the state's own service" do
    typing('Avery Exampleton', 'avery@example.com', '', '', '', '', '', '1')
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(shown).to include('https://privacy.ca.gov/drop/')
    expect(shown).to include('every 45 days')
    typing('Avery Exampleton', 'avery@example.com', 'avery.other@example.com', 'n', '', '', '', '', '6')
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(shown).not_to include('DROP')
    expect(state['profile']['email2']).to eq('avery.other@example.com')
    expect(shown).to include('both email addresses')
    FDB::Storage.save(state)
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call',
                                        'params' => { 'name' => 'fdb_setup', 'arguments' => { 'name' => 'Avery Exampleton', 'email' => 'avery@example.com', 'place' => 'california' } } })['result']
    expect(result['content'][0]['text']).to include('privacy.ca.gov/drop')
  end

  it 'says where letters go from with your own domain and several addresses' do
    typing('Avery Exampleton', 'avery@example.com', 'a@example.org, b@example.net', 'n', 'optout.example.net', '', '', '', '6')
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(shown).to include('Each broker is written from an address of its own at optout.example.net')
    expect(shown).to include('Letters give brokers avery@example.com, a@example.org, b@example.net to find you by.')
    expect(shown).not_to include('both email addresses')
    typing('', '', '', '', '-', '', '', '', '')
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(state['profile']).not_to have_key('alias_domain')
    expect(shown).to include('Letters will list all 3 email addresses')
  end
end
