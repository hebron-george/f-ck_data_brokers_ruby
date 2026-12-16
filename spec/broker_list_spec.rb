# frozen_string_literal: true

# The broker list: registries, reviewed reports and platforms, and your own copy of it.
RSpec.describe 'the broker list' do
  registry_text = FdbSupport::REGISTRY
  oregon = 'LICENSE NO.,FACILITY NAME,DOING BUSINESS AS,UPDATE DATE,OPT OUT EMAIL,OPT OUT STREET ADDRESS,OPT OUT PHONE,OPT OUT WEBSITE,ADDITIONAL WEBSITE,OPT OUT OTHER METHODS,OPT OUT NARRATIVE' + "\n" \
           '"DATA-00009","Example Broker 7 LLC","Seven","01/03/2025","OptOut@Broker7.example.com","1 Sample Street","555-0100","broker7.example.com","","https://broker7.example.com/dont_sell","Visit our page"' + "\n" \
           '"DATA-00010","Brand New Broker LLC","","11/07/2025","privacy@brandnew.example.com","","","brandnew.example.com","","call us","Email us"' + "\n" \
           '"DATA-00011","Form Only Broker Inc","","12/16/2025","","","","formonly.example.com","","",""' + "\n" \
           '"","No Licence Row","","","","","","","","",""' + "\n"
  texas = "Registration Number,Full Legal Name,Data Broker Email Address,Website,Consumer Rights Link\n" \
          "20240001,\"Brand New Broker, LLC\",tx@brandnew.example.com,brandnew.example.com,https://brandnew.example.com/rights\n" \
          "20240002,Texas Only Broker LLC,Privacy@TexasOnly.example.com,www.texasonly.example.com,https://texasonly.example.com/optout\n" \
          "n/a,No Number Row,,,\n"

  let(:shipped_more) { FDB::Storage::DATA.join('more_brokers.json') }
  let(:shipped_platforms) { FDB::Storage::DATA.join('platforms.json') }

  def json_of(path)
    JSON.parse(File.read(path, encoding: 'UTF-8'))
  end

  def bundled
    json_of(FDB::Registry.bundled_list)
  end

  def brokers_of(requests)
    requests.map { |r| r['broker'] }
  end

  # The registries as they are, but with `changes` made to each.
  def sources_with(changes)
    stub_const('FuckDataBrokers::Registry::SOURCES', FDB::Registry::SOURCES.map { |source| source.merge(changes) })
  end

  def write_more(content, name = 'more.json')
    path = home.join(name)
    path.write(JSON.generate(content))
    FDB::Registry.more_list = path
  end

  # Build the list from test text: California through the downloader, the others from files as a person would supply them.
  def gathered(texts, old = nil, least: 1)
    calls, files = [], {}
    texts.each do |key, text|
      next if key == 'ca' || !text.is_a?(String)

      file = home.join(key + '.csv')
      file.write(text)
      files[key] = file.to_s
    end
    fetcher = lambda do |url, known = nil|
      calls << [url, known]
      text = texts['ca']
      raise text if text.is_a?(Exception)
      next [nil, known] if text.nil?

      [text, { 'etag' => '"v-ca"', 'last_modified' => '' }]
    end
    FDB::Registry.more_list = home.join('more.json')
    data, problems = nil
    RSpec::Mocks.with_temporary_scope do
      sources_with('least' => least)
      data, problems = FDB::Registry.gather(old, fetcher: fetcher, files: files)
    end
    @calls = calls
    [data, problems]
  end

  it 'reads the real columns of the registry and invents nothing' do
    expect(FDB::Roster.import_registry(state, registry_text)).to eq({ 'in_registry' => 30, 'new' => 30, 'with_email' => 30 })
    broker = state['brokers']['ca-7']
    expect(broker['name']).to eq('Example Broker 7')
    expect(broker['email']).to eq('privacy@broker7.example.com')
    expect(broker['rights_url']).to eq('https://broker7.example.com/privacy')
    expect(FDB::Roster.import_registry(state, registry_text)['new']).to eq(0), 'importing twice adds nothing'
    expect { FDB::Roster.import_registry(state, "Wrong,Columns\n1,2\n") }.to raise_error(FDB::Errors::Oops)
    lines = registry_text.split("\n", -1)
    expect { FDB::Roster.import_registry(state, lines[0] + "\n" + lines[2, 3].join("\n") + "\n") }.to raise_error(FDB::Errors::Oops)
  end

  it 'gets the broker list first for letters when there is none' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california')
    expect(FDB::Roster).to receive(:load_brokers).once.with(state) { |given| FDB::Roster.import_registry(given, registry_text) }
    expect(output_of { FDB::Commands.do_letters(state, 3, '') }).to include('Wrote 3 letters')
    RSpec::Mocks.space.proxy_for(FDB::Roster).reset
    expect(FDB::Roster).not_to receive(:load_brokers)
    output_of { FDB::Commands.do_letters(state, 3, '') }
  end

  it 'never writes to a platform unless it is named, and leaves its account alone unless asked' do
    shipped = json_of(shipped_platforms)
    expect(shipped['platforms'].size).to be > 10
    shipped['platforms'].each do |entry|
      expect(entry.keys - %w[name email website rights_url delete_url export_url evidence checked]).to eq([]), entry['name']
      expect(entry['evidence']).to match(%r{\Ahttps://}), entry['name'] + ' says where it was read'
      expect(entry['checked']).to match(/\A\d{4}-\d\d-\d\d\z/)
      expect(entry.select { |key, _| key.end_with?('_url') }.values.all? { |value| value.to_s.start_with?('https://') }).to be(true), entry['name']
    end
    FDB::Registry.apps_list = shipped_platforms
    found = FDB::Registry.read_more
    expect(found.size).to eq(shipped['platforms'].size), 'every shipped platform has a name, a way to reach it and evidence'
    expect(found.all? { |key, broker| key.start_with?('app-') && broker['source'] == 'platform, read on its own pages' }).to be(true)
    person('eu')
    FDB::Roster.take(state, found)
    named = found.values.find { |broker| FDB::Util.present?(broker['email']) }
    # The routine, plain letters and the forms page never touch a platform.
    everyone = FDB::Tracker.prepare(state, 9999) + FDB::Tracker.prepare_forms(state, 9999)
    expect(everyone.size).to be > 5
    expect(everyone.select { |r| r['broker'].start_with?('app-') }).to eq([])
    expect(FDB::Tracker.prepare(state, 9999)).to eq([]), 'a second pass, as the routine makes, still writes to no platform'
    expect(state['requests'].values.select { |r| r['broker'].start_with?('app-') }).to eq([])
    # Named, it gets a letter that leaves the account alone.
    kept = FDB::Tracker.prepare(state, 5, named['name'])
    expect(kept.size).to eq(1)
    expect(kept[0]['body']).to include('I am not asking you to close it')
    expect(kept[0]['body']).to include('Article 17'), 'the law of the place the person lives is still the one quoted'
    expect(kept[0]['body']).not_to include('closes the account')
    expect(kept[0]['body']).not_to include('This request covers all records you hold about me, not just a single listing.')
    # Asked for everything, the letter says so in words nobody can misread. An AI cannot ask for that.
    state['requests'].delete(kept[0]['ref'])
    everything = FDB::Tracker.prepare(state, 5, named['name'], everything: true)
    expect(everything[0]['body']).to include('this closes the account and cannot be undone')
    expect(everything[0]['body']).not_to include('I am not asking you to close it')
    state['requests'].delete(everything[0]['ref'])
    FDB::Storage.save(state)
    written = FDB::MCPServer.call_tool('fdb_write_letters', { 'match' => named['name'], 'everything' => 'yes' })
    expect(written['written']).to eq(1)
    expect(File.read(written['letters'][0]['draft'], encoding: 'UTF-8')).to include('I am not asking you to close it')
    # "everything" changes nothing for a broker: its letter is the same one as before.
    broker = state['brokers'].find { |key, _| key.start_with?('ca-') }[1]
    profile = state['profile']
    expect(FDB::Templates.first_letter(profile, broker, 'gdpr', 'req-00000000')).to eq(FDB::Templates.first_letter(profile, broker, 'gdpr', 'req-00000000', nil))
    # The company's own pages are shown, and the list reports a platform as what it is.
    expect(FDB::Roster.apps(state, named['name']).map { |item| item['name'] }).to eq([named['name']])
    expect(FDB::MCPServer.call_tool('fdb_apps', {})['platforms'].size).to eq(found.size)
    expect(FDB::Roster.apps(state).all? { |item| item['their_privacy_page'].to_s.start_with?('https://') || item['letter'].start_with?('letters') }).to be(true)
    sources_with('least' => 1, 'url' => '')
    report = FDB::Registry.write_list(home.join('list.json'))
    expect(report['new']).not_to be_empty
    expect(report['new'].all? { |name| name.end_with?('(a platform, not a broker)') }).to be(true)
  end

  it 'writes to a reported broker of one place only for people who live there' do
    FDB::Registry.more_list = shipped_more
    shipped = json_of(shipped_more)['brokers']
    expect(shipped).not_to be_empty
    shipped.each do |entry|
      expect(entry.keys - %w[name email website rights_url evidence checked only business request_subject]).to eq([]), entry['name']
      expect(entry['evidence']).to match(%r{\Ahttps://}), entry['name'] + ' says where it was read'
      expect(entry.fetch('only', []) - FDB::Laws::PLACES.keys).to eq([]), entry['name']
      if entry.fetch('only', []).include?('us_other')
        expect(FDB::Laws::US_PLACES - entry['only']).to eq([]), entry['name'] + ': a broker for "another US state" is written to from every US place'
      end
      expect(entry.fetch('business', true)).to be(true), entry['name'] + ': "business" is true or absent'
    end
    found = FDB::Registry.read_more
    expect(found.size).to eq(shipped.size)
    # work-contact sellers wait for "business on"
    local = found.select { |_, broker| broker['only'] == ['eu'] && FDB::Util.present?(broker['email']) && !broker['business'] }.keys
    expect(local).not_to be_empty
    person('california')
    FDB::Roster.take(state, found)
    expect(local & brokers_of(FDB::Tracker.prepare(state, 9999) + FDB::Tracker.prepare_forms(state, 9999))).to eq([]), 'someone in California is never made to write to them'
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', '', 'Austria', 'eu')
    expect((local & brokers_of(FDB::Tracker.prepare(state, 9999))).sort).to eq(local.sort), 'someone in the European Union is'
  end

  it 'takes email for PublicRecords and keeps its listing removal form' do
    FDB::Registry.more_list = shipped_more
    key = 'more-publicrecords-us'
    entry = FDB::Registry.read_more[key]
    expect(entry).to eq(bundled['brokers'][key])
    expect(entry['email']).to eq('support@' + 'publicrecords.us')
    expect(entry['rights_url']).to eq('https://dashboard.mypublicrecords.us/opt-out')
    expect(entry['only'].sort).to eq(FDB::Laws::US_PLACES.sort)
    person
    FDB::Roster.take(state, { key => entry.merge('email' => '') })
    sheet = FDB::Tracker.prepare_forms(state, 10, 'PublicRecords.us')[0]
    FDB::Roster.take(state, { key => entry })
    expect(FDB::Records.form_waiting(sheet)).to be_falsey
    expect(File.read(sheet['draft'], encoding: 'UTF-8')).to include('To: ' + entry['email'])
    expect(FDB::Records.unsent(state).map { |item| item['ref'] }).to eq([sheet['ref']])
    expect(FDB::Tracker.prepare(state, 20, 'PublicRecords.us')).to eq([])
    FDB::Tracker.mark_sent(state, [sheet['ref']])
    FDB::Roster.take(state, { key => entry.merge('email' => '') })
    FDB::Roster.take(state, { key => entry })
    expect(FDB::Records.unsent(state)).to eq([])
  end

  it 'covers EU directories and the joint Czech and Slovak office' do
    FDB::Registry.more_list = shipped_more
    listed = FDB::Registry.read_more
    brokers = bundled['brokers']
    names = ['AddressPoint AB', 'Dun & Bradstreet Czech', 'Dun & Bradstreet Slovakia', 'Infoservice i Kalmar', 'SUPEReROI', 'TSmedia']
    keys = listed.select { |_, entry| names.any? { |word| entry['name'].include?(word) } }.keys
    expect(keys.size).to eq(5)
    keys.each do |key|
      expect(listed[key]['only']).to eq(['eu'])
      expect(brokers[key]).to eq(listed[key])
    end
    person('california')
    FDB::Roster.take(state, listed.slice(*keys))
    expect(keys & brokers_of(FDB::Tracker.prepare_forms(state, 9999))).to eq([])
    state['profile']['place'] = 'eu'
    letters = brokers_of(FDB::Tracker.prepare(state, 9999)) & keys
    expect(letters).to match_array(%w[more-addresspoint-ab more-dun-bradstreet-czech-republic-and-slovakia more-infoservice-i-kalmar-ab more-tsmedia-telefonski-imenik-slovenije-tis])
    forms = brokers_of(FDB::Tracker.prepare_forms(state, 9999)) & keys
    expect(forms.size).to eq(1)
    expect(listed[forms[0]]['rights_url']).to eq('https://adressfakta.se/registerutdrag/')
  end

  it 'uses the AllPeople removal tool only for US work contacts' do
    FDB::Registry.more_list = shipped_more
    key = 'more-allpeople'
    entry = FDB::Registry.read_more[key]
    expect(bundled['brokers'][key]).to eq(entry)
    expect(entry['only'].sort).to eq(FDB::Laws::US_PLACES.sort)
    expect([entry['rights_url'], entry['email']]).to eq(['https://allpeople.com/removal', ''])
    person('california')
    FDB::Roster.take(state, { key => entry })
    expect(FDB::Tracker.prepare_forms(state)).to eq([])
    expect(brokers_of(FDB::Tracker.prepare_forms(state, 10, 'AllPeople'))).to eq([key])
  end

  it 'keeps the New Zealand and Singapore routes in their own markets' do
    FDB::Registry.more_list = shipped_more
    found = FDB::Registry.read_more
    person('new_zealand')
    FDB::Roster.take(state, found.slice('more-data-iq', 'more-recordowl'))
    expect(brokers_of(FDB::Tracker.prepare(state, 20, 'Data-IQ'))).to eq(['more-data-iq'])
    expect(FDB::Tracker.prepare_forms(state, 10, 'RecordOwl')).to eq([])
    state['profile']['place'] = 'singapore'
    expect(FDB::Tracker.prepare_forms(state)).to eq([]), 'work contacts are off by default'
    expect(brokers_of(FDB::Tracker.prepare_forms(state, 10, 'RecordOwl'))).to eq(['more-recordowl'])
    expect(found['more-recordowl']['email']).to eq('')
    expect(found['more-recordowl']['rights_url']).to eq('https://recordowl.com/contact?topic=data')
  end

  it 'points Kerko to its profile removal instructions' do
    FDB::Registry.more_list = shipped_more
    kerko = FDB::Registry.read_more['more-kerko']
    expect([kerko['only'], kerko['business'], kerko['email'], kerko['rights_url']]).to eq([['kosovo'], true, '', 'https://kerko.com/en/privacy'])
  end

  it 'gives TodosBiz one optional route for its supported markets' do
    FDB::Registry.more_list = shipped_more
    key = 'more-todosbiz'
    entry = FDB::Registry.read_more[key]
    expect([entry['rights_url'], entry['email']]).to eq(['https://www.todosbiz.com/en/contact', ''])
    expect(entry['only']).to match_array(%w[costa_rica el_salvador nicaragua panama dominican_republic jamaica barbados bahamas belize guatemala honduras trinidad_tobago guyana suriname])
    person('mexico')
    FDB::Roster.take(state, { key => entry })
    expect(FDB::Tracker.prepare_forms(state, 10, 'TodosBiz')).to eq([])
    %w[belize guatemala honduras trinidad_tobago guyana suriname].each do |place|
      state['profile']['place'] = place
      request = FDB::Tracker.prepare_forms(state, 10, 'TodosBiz')[0]
      expect(request['law']).to eq('policy')
      expect(request['body']).to include('your privacy policy')
      state['requests'].delete(request['ref'])
    end
    state['profile']['place'] = 'jamaica'
    expect(FDB::Tracker.prepare_forms(state)).to eq([])
    FDB::Roster.business(state, true)
    expect(brokers_of(FDB::Tracker.prepare_forms(state))).to eq([key])
  end

  it 'offers BatchData and the Vermont lookup across the US choices' do
    FDB::Registry.more_list = shipped_more
    entry = FDB::Registry.read_more['more-batchdata-entree']
    expect(entry['only'].sort).to eq(FDB::Laws::US_PLACES.sort)
    expect(entry['rights_url']).to eq('https://batchdata.io/your-privacy-choices')
    expect(FDB::Util.blank?(entry['email'])).to be(true)
    (FDB::Laws::US_PLACES + ['other']).each do |place|
      tips = FDB::Person.more({ 'profile' => { 'place' => place } })
      expect(tips.any? { |line| line.include?('bizfilings.vermont.gov/databrokersearch/Search') }).to eq(place != 'other'), place
    end
  end

  it 'covers Argentina and Paraguay with one Dateas form' do
    FDB::Registry.more_list = shipped_more
    key = 'more-dateas'
    entry = FDB::Registry.read_more[key]
    expect(entry['only']).to eq(%w[argentina paraguay])
    expect(entry).to eq(bundled['brokers'][key])
    person('paraguay')
    FDB::Roster.take(state, { key => entry })
    expect(brokers_of(FDB::Tracker.prepare_forms(state))).to eq([key])
  end

  it 'matches the published request routes of Argentina and Mexico' do
    FDB::Registry.more_list = shipped_more
    found = FDB::Registry.read_more
    person('argentina')
    FDB::Roster.take(state, found.slice('more-dateas', 'more-riesgo-online', 'more-b2bhint'))
    expect(brokers_of(FDB::Tracker.prepare_forms(state))).to eq(['more-dateas'])
    request = FDB::Tracker.prepare(state, 20, 'Riesgo Online')[0]
    expect(request['subject']).to eq('DERECHO DE RECTIFICACIÓN, ACTUALIZACIÓN O SUPRESIÓN [' + request['ref'] + ']')
    expect(request['body']).to include('Law No. 25,326')
    expect(FDB::Tracker.prepare(state, 1)[0]['subject']).to include(FDB::Laws::LAW_NAME['ley_25326'])
    expect(FDB::Tracker.prepare_forms(state, 10, 'B2BHint')).to eq([])
    state['profile']['place'] = 'mexico'
    expect(FDB::Tracker.prepare_forms(state)).to eq([])
    expect(brokers_of(FDB::Tracker.prepare_forms(state, 10, 'B2BHint'))).to eq(['more-b2bhint'])
  end

  it 'keeps Serasa preferences and Swedish identity checks personal' do
    FDB::Registry.more_list = shipped_more
    brokers = FDB::Registry.usable(bundled['brokers'])
    person('brazil')
    state['brokers'].clear
    FDB::Roster.take(state, brokers.slice('more-serasa', 'more-marknadsinformation-analys-mia-ab'))
    expect(FDB::Tracker.prepare(state)).to eq([])
    forms = FDB::Tracker.prepare_forms(state)
    expect(forms.size).to eq(1)
    expect(forms[0]['broker']).to eq('more-serasa')
    expect(forms[0]['body']).to include('Quero interromper')
    expect(forms[0]['body']).not_to include(state['profile']['name'])
    expect(FDB::Addresses.form_url(brokers[forms[0]['broker']])).to end_with('/gerenciar-preferencias')
    state['profile']['place'] = 'eu'
    expect(FDB::Tracker.prepare(state)).to eq([])
    swedish = FDB::Tracker.prepare_forms(state)
    expect(swedish.size).to eq(1)
    expect(swedish[0]['body']).to include('DM-spärr')
  end

  it 'shares privacy routes, and replaces superseded drafts' do
    FDB::Registry.more_list = shipped_more
    raw = bundled['brokers']
    brokers = FDB::Registry.usable(raw)
    %w[or-data-00112 or-data-00275 tx-20250138 tx-20260176 or-data-00467 tx-20260118].each do |key|
      expect(brokers).not_to include(key)
      expect(brokers).to include(raw[key]['same_as'])
    end
    %w[ca-1350 tx-20250120 ca-1234 or-data-00313 tx-20250174].each { |key| expect(brokers).not_to include(key) }
    %w[ca-1173 ca-1421 ca-1746].each do |key|
      expect(brokers[key]['email']).to eq(FDB::Registry.corrections['found'][key]['email'])
      expect(brokers[key]['email']).not_to eq(raw[key]['email'])
    end
    person('california')
    FDB::Roster.take(state, { 'ca-1746' => raw['ca-1746'] })
    drafts = FDB::Tracker.prepare(state, 20, 'DealMachine')
    expect(drafts.size).to eq(1)
    FDB::Roster.take(state, { 'ca-1746' => brokers['ca-1746'] })
    expect(drafts[0]['subject']).to eq('Privacy Rights Request [' + drafts[0]['ref'] + ']')
    expect(state['brokers']['ca-1746']['email']).to eq(brokers['ca-1746']['email'])
  end

  it 'lets a refresh drop a broker\'s special subject' do
    FDB::Registry.more_list = shipped_more
    person('argentina')
    key = 'more-riesgo-online'
    entry = FDB::Registry.read_more[key]
    FDB::Roster.take(state, { key => entry })
    expect(state['brokers'][key]).to include('request_subject')
    entry.delete('request_subject')
    FDB::Roster.take(state, { key => entry })
    expect(FDB::Tracker.prepare(state, 20, 'Riesgo Online')[0]['subject']).to include(FDB::Laws::LAW_NAME['ley_25326'])
  end

  it 'writes to a seller of work contacts only once the person turns it on' do # issue 94
    write_more({ 'brokers' => [
      { 'name' => 'Prospect Lists Example', 'email' => 'privacy@prospects.example.com', 'website' => 'https://prospects.example.com',
        'evidence' => 'https://prospects.example.com/lists', 'checked' => '2026-12-06', 'business' => true },
      { 'name' => 'People Finder Example', 'email' => 'privacy@finder.example.com', 'website' => 'https://finder.example.com',
        'evidence' => 'https://finder.example.com/about', 'checked' => '2026-12-06' }
    ] })
    found = FDB::Registry.read_more
    seller = found.find { |_, broker| broker['business'] }[0]
    finder = (found.keys - [seller]).first
    expect(found[finder]).not_to include('business')
    person('california')
    FDB::Roster.take(state, found)
    written = brokers_of(FDB::Tracker.prepare(state, 9999) + FDB::Tracker.prepare_forms(state, 9999))
    expect(written).to include(finder)
    expect(written).not_to include(seller), 'off until the person turns it on, for the routine too'
    expect(FDB::Roster.find_brokers(state, 'Prospect')['brokers'][0]['status']).to eq('sells work contacts; written to only after "business on"')
    expect(FDB::Tracker.status(state)['work_contact_sellers']).to start_with('not written to')
    # A word that merely appears in its name does not bring it in; its whole name writes to that one company.
    expect(FDB::Tracker.prepare(state, 9999, 'lists')).to eq([])
    named = FDB::Tracker.prepare(state, 9999, 'prospect lists example')
    expect(brokers_of(named)).to eq([seller])
    state['requests'].delete(named[0]['ref'])
    # Turned on, the next letters include it.
    expect(FDB::Roster.business(state, true)['written_to']).to be(true)
    made = FDB::Tracker.prepare(state, 9999)
    expect(brokers_of(made)).to eq([seller])
    # Turned off again, its unsent letter is thrown away and nothing new is written to it.
    expect(FDB::Roster.business(state, false)).to eq({ 'written_to' => false, 'companies' => 1, 'what' => FDB::Roster::WORK_CONTACTS })
    expect(state['requests']).not_to include(made[0]['ref'])
    expect(FDB::Tracker.prepare(state, 9999)).to eq([])
    # A letter that already went out carries on: its replies and reminders are still the person's.
    FDB::Roster.business(state, true)
    sent = FDB::Tracker.prepare(state, 1)[0]
    FDB::Tracker.mark_sent(state, [sent['ref']])
    FDB::Roster.business(state, false)
    expect(state['requests'][sent['ref']]['state']).to eq('sent')
    # Over MCP and on the command line it is the same switch; leaving out "on" only looks.
    FDB::Storage.save(state)
    expect(FDB::MCPServer.call_tool('fdb_business', { 'on' => 'yes' })['written_to']).to be(true)
    expect(FDB::MCPServer.call_tool('fdb_business', {})['written_to']).to be(true)
    expect(output_of { FDB::CLI.main(%w[business off]) }).to include('1 companies on your list sell work contacts. They are not written to.')
    expect(FDB::Storage.load['business']).to be(false)
  end

  it 'takes back the unsent letter when a list update marks a company as a seller of work contacts' do # issue 94
    entry = { 'name' => 'Prospect Lists Example', 'email' => 'privacy@prospects.example.com', 'website' => 'https://prospects.example.com',
              'evidence' => 'https://prospects.example.com/lists', 'checked' => '2026-12-06' }
    write_more({ 'brokers' => [entry] })
    person('california')
    FDB::Roster.take(state, FDB::Registry.read_more)
    waiting = FDB::Tracker.prepare(state, 9999).select { |r| r['broker'].start_with?('more-') }
    expect(waiting.size).to eq(1), 'before it is marked, everyone writes to it'
    write_more({ 'brokers' => [entry.merge('business' => true)] })
    sources_with('url' => '')
    FDB::Roster.load_brokers(state)
    seller = waiting[0]['broker']
    expect(state['brokers'][seller]['business']).to be(true), 'the mark reaches a copy of the list made before it'
    expect(state['requests']).not_to include(waiting[0]['ref']), 'the letter nobody saw yet is taken back'
    expect(brokers_of(FDB::Tracker.prepare(state, 9999))).not_to include(seller)
    # Someone who turned the class on keeps theirs.
    FDB::Roster.business(state, true)
    kept = FDB::Tracker.prepare(state, 9999).select { |r| r['broker'] == seller }
    expect(kept.size).to eq(1)
    FDB::Roster.load_brokers(state)
    expect(state['requests']).to include(kept[0]['ref'])
  end

  it 'corrects a registry typo in every copy of the list' do # issue 48
    # Each person's run reads the live California registry again, so a correction lives in more_brokers.json, never in brokers.json.
    FDB::Registry.more_list = shipped_more
    fixes = FDB::Registry.corrections
    row = bundled['brokers']['ca-1239'] # Adttribution, as California lists it
    expect(fixes['dead']).to include(row['email']), 'the shipped list keeps what the registry says; the fix sits beside it'
    fixed = FDB::Registry.usable({ 'ca-1239' => row })['ca-1239']
    expect([fixed['email'], fixed['rights_url']]).to eq([fixes['found']['ca-1239']['email'], fixes['found']['ca-1239']['rights_url']])
    # MaxMind: California and Texas give one employee's mailbox, which MaxMind asked people to stop using; Oregon gives the privacy team's.
    expect(FDB::Registry.usable(bundled['brokers'])['ca-1080']['email']).to eq(bundled['brokers']['or-data-00151']['email'])
  end

  it 'uses the list shipped with the tool without a connection' do
    counts = FDB::Roster.load_brokers(state) # the specs have no connection
    expect(counts['from']).to eq('the list shipped with this tool')
    expect(state['brokers'].size).to be > 100
  end

  it 'drops from a copy of the list made before a company merged or left out later' do
    person('california')
    state['brokers'] = [%w[ca-1 Alpha\ Data], ['tx-2', 'Alpha Data Marketing'], ['tx-3', 'Beta Data Corp'], ['or-data-4', 'Gamma Tax Office']]
                       .to_h { |key, name| [key, { 'name' => name, 'email' => 'privacy@' + key + '.example.com', 'website' => '' }] }
    written = FDB::Tracker.prepare(state, 10).to_h { |r| [r['broker'], r] }
    FDB::Tracker.mark_sent(state, [written['tx-3']['ref']]) # written to before the list learned Beta is Alpha's copy
    later = { 'ca-1' => { 'name' => 'Alpha Data', 'email' => 'privacy@ca-1.example.com', 'website' => '' },
              'tx-2' => { 'name' => 'Alpha Data Marketing', 'email' => 'privacy@ca-1.example.com', 'website' => '', 'same_as' => 'ca-1' },
              'tx-3' => { 'name' => 'Beta Data Corp', 'email' => 'privacy@tx-3.example.com', 'website' => '', 'same_as' => 'ca-5' },
              'ca-5' => { 'name' => 'Beta Data', 'email' => 'privacy@ca-5.example.com', 'website' => '' },
              'or-data-4' => { 'name' => 'Gamma Tax Office', 'email' => 'privacy@or-data-4.example.com', 'website' => '' } }
    allow(FDB::Registry).to receive(:gather).and_return([{ 'brokers' => later, 'sources' => {} }, []])
    allow(FDB::Registry).to receive(:corrections).and_return({ 'left_out' => { 'or-data-4' => { 'why' => 'a tax office' } } })
    expect(FDB::Roster.load_brokers(state)['dropped']).to eq(2)
    expect(state['brokers']).not_to include('tx-2'), 'the second copy of Alpha is gone, and so is its unsent letter'
    expect(state['brokers']).not_to include('or-data-4')
    expect(brokers_of(state['requests'].values).sort).to eq(%w[ca-1 tx-3])
    expect(state['brokers']['tx-3']['same_as']).to eq('ca-5'), 'a letter that went out keeps its broker, for the replies'
    expect(FDB::Tracker.prepare(state, 10)).to eq([]), 'Beta was asked through its other copy; nobody gets a second letter'
  end

  it 'never writes again to a merged copy kept for replies' do
    person('california')
    state['brokers'] = {
      'tx-3' => { 'name' => 'Beta Data Corp', 'email' => 'privacy@tx-3.example.com', 'website' => '' },
      'ca-5' => { 'name' => 'Beta Data', 'email' => 'privacy@ca-5.example.com', 'website' => '' },
      'tx-form' => { 'name' => 'Form Beta Corp', 'email' => '', 'website' => 'https://formbeta.example.com', 'rights_url' => 'https://formbeta.example.com/optout' },
      'ca-form' => { 'name' => 'Form Beta', 'email' => '', 'website' => 'https://formbeta.example.com', 'rights_url' => 'https://formbeta.example.com/optout' }
    }
    first = FDB::Tracker.prepare(state, 1, 'Beta Data Corp')[0]
    FDB::Tracker.mark_sent(state, [first['ref']])
    form_request = FDB::Tracker.prepare_forms(state, 1, 'Form Beta Corp')[0]
    FDB::Tracker.mark_sent(state, [form_request['ref']])
    FDB::Roster.forget(state, { 'tx-3' => 'ca-5', 'tx-form' => 'ca-form' })
    # Once the old request finishes and ages past AGAIN_DAYS, only the canonical copy should be written to.
    first['state'] = 'done'
    first['sent_at'] = FDB::Clock.now - (FDB::Tracker::AGAIN_DAYS + 1) * FDB::Clock::DAY
    second_round = FDB::Tracker.prepare(state, 10)
    expect(brokers_of(second_round)).to eq(['ca-5']), 'only the canonical entry gets the next letter, never the merged alias'
    # Even while ca-5 is actively sent, a follow-up prepare() must never draft a letter to the merged alias.
    FDB::Tracker.mark_sent(state, [second_round[0]['ref']])
    expect(FDB::Tracker.prepare(state, 10)).to eq([]), 'the merged alias is not drafted while the canonical entry is open'
    # Same for form-only aliases kept for replies.
    state['requests'].delete(form_request['ref'])
    expect(brokers_of(FDB::Tracker.prepare_forms(state, 10))).to eq(['ca-form']), 'only the canonical form-only entry gets a form sheet'
  end

  it 'ships a bundled list that is real and credited' do
    list = bundled
    expect(list['sources'].keys.sort).to eq(FDB::Registry::SOURCES.map { |source| source['key'] }.sort)
    FDB::Registry::SOURCES.each do |source|
      expect(list['credit']).to include(source['name'])
      expect(list['sources'][source['key']]['url']).to eq(source['url'])
      expect(list['sources'][source['key']]['page']).to eq(source['page']), 'the monthly reminder sends people to the page in the bundled list'
      if source['url'].empty?
        expect(list['sources'][source['key']]['captured']).to match(/\A\d{4}-\d\d-\d\d\z/), 'a hand-refreshed registry says when it was taken'
      end
    end
    expect(FDB::Registry.usable(list['brokers']).size).to be > 100
    list['brokers'].each do |key, broker|
      expect(key).to match(/\A(?:ca-\d+|or-[a-z]+-\d+|tx-\d+|more-[a-z0-9-]+|app-[a-z0-9-]+)\z/)
      expect((broker.keys - %w[same_as delete_url export_url only business request_subject]).sort).to eq(%w[email name rights_url source website]), key
      if broker.key?('business')
        expect(broker['business']).to be(true)
        expect(key).to start_with('more-'), 'only a hand-added entry is marked as a seller of work contacts; registry entries are unchanged'
      end
      next unless broker.key?('same_as')

      expect(list['brokers']).to include(broker['same_as'])
      expect(list['brokers'][broker['same_as']]).not_to include('same_as'), 'a duplicate points at a real entry, never at another duplicate'
    end
  end

  it 'fetches only a registry whose website allows it' do
    allowed = FDB::Registry::SOURCES.select { |source| FDB::Util.present?(source['url']) }.map { |source| source['key'] }
    expect(allowed).to eq(['ca']), 'Oregon forbids automated fetching and Texas has no file to fetch; a person downloads those'
    calls = []
    FDB::Registry.more_list = home.join('more.json')
    FDB::Registry.gather(nil, fetcher: lambda { |url, _known = nil|
      calls << url
      [registry_text, {}]
    })
    expect(calls).to eq([FDB::Registry::REGISTRY_URL])
  end

  it 'reads Oregon and Texas, and writes to a company listed twice only once' do
    found = FDB::Registry.read_oregon(oregon)
    expect(found.keys.sort).to eq(%w[or-data-00009 or-data-00010 or-data-00011])
    expect(found['or-data-00009']).to eq({ 'name' => 'Example Broker 7 LLC', 'email' => 'optout@broker7.example.com', 'website' => 'broker7.example.com',
                                           'rights_url' => 'https://broker7.example.com/dont_sell', 'source' => 'oregon registry' })
    expect(found['or-data-00011']['email']).to eq(''), 'a broker with no email is kept; its form page is its route'
    from_texas = FDB::Registry.read_texas(texas)
    expect(from_texas.keys.sort).to eq(%w[tx-20240001 tx-20240002])
    expect(from_texas['tx-20240002']).to eq({ 'name' => 'Texas Only Broker LLC', 'email' => 'privacy@texasonly.example.com', 'website' => 'www.texasonly.example.com',
                                              'rights_url' => 'https://texasonly.example.com/optout', 'source' => 'texas registry' })
    %i[read_oregon read_texas].each do |reader|
      expect { FDB::Registry.public_send(reader, "Wrong,Columns\n1,2\n") }.to raise_error(FDB::Errors::Oops)
    end
    expect(FDB::Registry.name_key('Example Broker 7, Inc. d/b/a Seven')).to eq(FDB::Registry.name_key('EXAMPLE BROKER 7 LLC'))
    expect(FDB::Registry.name_key('Example Broker 7')).not_to eq(FDB::Registry.name_key('Example Broker 70'))
    data, problems = gathered({ 'ca' => registry_text, 'or' => oregon, 'tx' => texas })
    expect(problems).to eq([])
    expect(data['brokers']['or-data-00009']['same_as']).to eq('ca-7'), 'California listed it first'
    expect(data['brokers']['tx-20240001']['same_as']).to eq('or-data-00010'), 'Oregon listed it before Texas'
    expect(data['brokers']['ca-7']).not_to include('same_as')
    expect(FDB::Registry.usable(data['brokers']).size).to eq(33), '30 from California, 2 only Oregon has, 1 only Texas has'
    # An address known to be dead gives way to the one another registry lists for the same company, or to none.
    twice = { 'ca-1' => { 'name' => 'Twice Listed LLC', 'email' => 'gone@dead.example.com', 'website' => 'https://twice.example.com' },
              'tx-1' => { 'name' => 'Twice Listed', 'email' => 'privacy@twice.example.com', 'website' => 'https://twice.example.com', 'same_as' => 'ca-1' },
              'ca-2' => { 'name' => 'Once Listed LLC', 'email' => 'Gone@Other.example.com', 'website' => 'https://once.example.com' } }
    expect(FDB::Registry.usable(twice).values.map { |b| b['email'] }).to eq(['gone@dead.example.com', 'Gone@Other.example.com']), 'nothing changes while no address is marked dead'
    write_more({ 'dead' => { 'gone@dead.example.com' => 'no mail records', 'gone@other.example.com' => 'no mail records' } }, 'dead.json')
    expect(FDB::Registry.usable(twice).transform_values { |b| b['email'] }).to eq({ 'ca-1' => 'privacy@twice.example.com', 'ca-2' => '' })
    # A registrant that has closed, or that its own pages show is no broker, is written to by nobody.
    write_more({ 'left_out' => { 'ca-2' => { 'name' => 'Once Listed LLC', 'checked' => '2026-11-29', 'why' => 'closed' } } }, 'dead.json')
    expect(FDB::Registry.usable(twice).keys).to eq(['ca-1'])
    shipped = json_of(shipped_more)
    expect(shipped['left_out']).not_to be_empty
    expect(shipped['left_out'].values.all? { |entry| FDB::Util.present?(entry['name']) && FDB::Util.present?(entry['checked']) && entry.fetch('why', '').length > 20 })
      .to be(true), 'every registrant left out says when it was read and why'
    expect(data['sources']['or']['captured']).to match(/\A\d{4}-\d\d-\d\d\z/)
  end

  # Issue 35: 5x5's registered address stopped taking mail. Once it is marked dead, nothing more goes there.
  it 'sends everything waiting to the address the list has when it goes' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.org', '', '', '', 'other')
    two = { 'ca-1' => { 'name' => 'One Listed LLC', 'email' => 'gone@one.example.com' }, 'or-1' => { 'name' => 'One', 'email' => 'privacy@one.example.com', 'same_as' => 'ca-1' },
            'ca-2' => { 'name' => 'Two Listed LLC', 'email' => 'gone@two.example.com' }, 'or-2' => { 'name' => 'Two', 'email' => 'privacy@two.example.com', 'same_as' => 'ca-2' } }
    FDB::Roster.take(state, FDB::Registry.usable(two))
    first = FDB::Tracker.prepare(state, 2)[0]
    FDB::Tracker.mark_sent(state, [first['ref']])
    first['due_at'] = 1
    FDB::Tracker.chase(state) # a reminder waits, written while the old address was the only one known
    write_more({ 'dead' => { 'gone@one.example.com' => 'no mail records', 'gone@two.example.com' => 'no mail records' } }, 'dead.json')
    FDB::Roster.take(state, FDB::Registry.usable(two))
    expect(FDB::Records.unsent(state).map { |i| [i['label'], i['to']] }.sort).to eq([%w[reminder privacy@one.example.com], %w[request privacy@two.example.com]])
  end

  # Issue 104: letters written from a copy of the list made before 5x5's and Adttribution's addresses were found dead
  # still went there, because only "brokers" and "auto" refreshed a person's copy. The first run after the lists change does.
  it 'brings a copy of the list made before an update up to date before anything goes' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.org', '', '', '', 'other')
    two = { 'ca-1' => { 'name' => 'One Listed LLC', 'email' => 'gone@one.example.com', 'website' => '' },
            'tx-1' => { 'name' => 'One Listed LLC', 'email' => 'privacy@one.example.com', 'website' => '', 'same_as' => 'ca-1' } }
    FDB::Roster.take(state, FDB::Registry.usable(two)) # the copy as the version before the update made it
    letter = FDB::Tracker.prepare(state, 1)[0]
    FDB::Storage.save(state)
    expect(FDB::Records.unsent(state)[0]['to']).to eq('gone@one.example.com')
    expect(File.read(letter['draft'], encoding: 'UTF-8')).to include('To: gone@one.example.com')
    FDB::Registry.more_list.write(JSON.generate({ 'dead' => { 'gone@one.example.com' => 'no mail records' } })) # the update
    gathers = 0
    allow(FDB::Registry).to receive(:gather) do |*|
      gathers += 1
      [{ 'brokers' => JSON.parse(JSON.generate(two)), 'sources' => {} }, []]
    end
    output_of do
      expect(FDB::CLI.main(['status'])).to eq(0)
      expect(FDB::CLI.main(['status'])).to eq(0)
    end
    expect(gathers).to eq(1), 'once after the update, not on every run'
    expect(FDB::Records.unsent(FDB::Storage.load).map { |i| [i['ref'], i['to']] }).to eq([[letter['ref'], 'privacy@one.example.com']])
    expect(File.read(letter['draft'], encoding: 'UTF-8')).to include('To: privacy@one.example.com'), 'the saved draft must match the send queue'
    FDB::Registry.more_list.write(JSON.generate({ 'dead' => { 'gone@one.example.com' => 'no mail records' }, 'same' => {} })) # another update
    gathers = 0
    FDB::MCPServer.call_tool('fdb_status', {})
    expect(gathers).to eq(1), 'an AI over MCP gets the same'
    FDB::MCPServer.call_tool('fdb_import_brokers', {})
    expect(gathers).to eq(2), 'loading the list on purpose loads it once, not once more first'
  end

  # Connatix answered that it holds cookie IDs only and cannot match a named person; its page is the way in.
  it 'makes a letter waiting for a company now reached only by its page into its form sheet' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.org', '', '', '', 'other')
    listed = { 'ca-1' => { 'name' => 'Cookie Only LLC', 'email' => 'privacy@cookie.example.com', 'website' => 'www.other.example.com', 'rights_url' => 'www.other.example.com;' },
               'ca-2' => { 'name' => 'Ordinary Broker LLC', 'email' => 'privacy@ordinary.example.com', 'website' => '', 'rights_url' => '' } }
    FDB::Roster.take(state, FDB::Registry.usable(listed))
    letters = FDB::Tracker.prepare(state, 2).to_h { |r| [state['requests'][r['ref']]['broker'], r['ref']] }
    write_more({ 'dead' => { 'privacy@cookie.example.com' => 'answers that it cannot match a request naming a person' },
                 'found' => { 'ca-1' => { 'rights_url' => 'portal.cookie.example.com/data-rights-request', 'why' => 'the page it names' } } })
    FDB::Roster.take(state, FDB::Registry.usable(listed))
    moved = state['requests'][letters['ca-1']]
    expect(FDB::Records.form_waiting(moved)).to be_truthy
    expect(moved['body']).to include(letters['ca-1']), 'the form sheet carries its reference'
    expect(FDB::Records.unsent(state).map { |i| [i['ref'], i['to']] }).to eq([[letters['ca-2'], 'privacy@ordinary.example.com']]), 'nothing is left to mail to nobody'
    expect(Pathname(FDB::Pages.write_forms_page(state)).read).to include('https://portal.cookie.example.com/data-rights-request')
  end

  # Read on each company's own pages: three take requests through their form or by phone and name no address for them,
  # and one registry address is a named person's mailbox while the privacy policy gives the privacy team's.
  it 'never mails a company that takes requests only on its own page' do
    FDB::Registry.more_list = shipped_more
    fixes = FDB::Registry.corrections
    raw = bundled['brokers']
    listed = FDB::Registry.usable(raw)
    %w[ca-1026 ca-1248 ca-1439].each do |key|
      expect(fixes['dead']).to include(raw[key]['email']), 'the shipped list keeps what the registry says; the fix sits beside it'
      expect(listed[key]['email']).to eq('')
      expect(FDB::Addresses.form_url(listed[key])).to start_with('https://'), 'its own page is the way in'
    end
    expect(listed['ca-1248']['rights_url']).to eq(fixes['found']['ca-1248']['rights_url'])
    expect(fixes['dead']).to include(raw['ca-1194']['email'])
    expect(listed['ca-1194']['email']).to eq(fixes['found']['ca-1194']['email'])
  end

  # Issue 112: "Brand New Broker GmbH" boils down like Oregon's "Brand New Broker LLC". Joined, the LLC's letter would go
  # to the GmbH's mailbox and the GmbH would get none. A name with a different form is joined only on a shared domain.
  it 'lets two companies with one name keep their own letters' do
    more_texas = texas.sub("n/a,No Number Row,,,\n", "20240003,Brand New Broker GmbH,privacy@collector.example,collector.example,\n" \
                                                     "20240004,Brand New Broker Ltd,uk@privacy.brandnew.example.com,,\n")
    data, problems = gathered({ 'ca' => registry_text, 'or' => oregon, 'tx' => more_texas })
    expect(problems).to eq([])
    brokers = data['brokers']
    expect(brokers['tx-20240001']['same_as']).to eq('or-data-00010'), 'the same name and form is the same company'
    expect(brokers['tx-20240003']).not_to include('same_as'), 'another form and no shared domain: another company'
    expect(brokers['tx-20240004']['same_as']).to eq('or-data-00010'), 'another form, the same domain: one company'
    ready = FDB::Registry.usable(brokers)
    expect([ready['or-data-00010']['email'], ready['tx-20240003']['email']]).to eq(['privacy@brandnew.example.com', 'privacy@collector.example'])
    expect(FDB::Registry.legal_forms('Lead Intelligence, Inc. D/B/A Infutor Ltd').to_a).to eq(['us'])
    expect(FDB::Registry.domains({ 'email' => 'privacy@one.example', 'website' => 'shop.example.co.uk; https://two.example/privacy', 'rights_url' => '' }).to_a.sort)
      .to eq(%w[example.co.uk one.example two.example])
    expect(FDB::Registry.one_company({ 'name' => 'Atlas Data, Inc.', 'website' => 'x.onetrust.com/form' }, { 'name' => 'Atlas Data GmbH', 'rights_url' => 'https://y.onetrust.com/form' }))
      .to be(false), 'a privacy-request service many companies use joins nobody'
    expect(FDB::Registry.one_company({ 'name' => 'Zeta Global' }, { 'name' => 'ZETA GLOBAL CORP' })).to be(true), 'a name with no form can be any company of that name'
  end

  it 'chooses one address out of those the registries list for a company' do
    expect(FDB::Registry.designated([])).to eq('')
    expect(FDB::Registry.designated([%w[or optout@only.example.com]])).to eq('optout@only.example.com')
    three = [%w[ca legal@three.example.com], %w[or optout@three.example.com], %w[tx privacy@three.example.com]]
    expect(FDB::Registry.designated(three)).to eq('optout@three.example.com'), 'the address a registry asks for as the opt-out address'
    expect(FDB::Registry.designated([%w[ca privacy@four.example.com], %w[or accounting@four.example.com]])).to eq('privacy@four.example.com'), 'another department is not the opt-out desk'
    expect(FDB::Registry.designated([%w[ca legal@five.example.com], %w[tx privacy@five.example.com]])).to eq('legal@five.example.com')
    # An address marked dead is never a candidate, whichever registry lists it.
    twice = { 'ca-1' => { 'name' => 'Twice Listed LLC', 'email' => 'gone@dead.example.com', 'website' => '' },
              'or-data-00001' => { 'name' => 'Twice Listed LLC', 'email' => 'optout@twice.example.com', 'website' => '', 'same_as' => 'ca-1' } }
    write_more({ 'dead' => { 'gone@dead.example.com' => 'no mail records' } }, 'dead.json')
    expect(FDB::Registry.usable(twice)['ca-1']['email']).to eq('optout@twice.example.com')
  end

  it 'fills a gap with an address found on the company\'s pages, and does not split a company on a typo' do
    fixes = { 'dead' => { 'privacy@brandnew.example.com' => 'answers that it is not read for privacy requests',
                          'privacy@texasonly.example.com' => 'answers that it holds cookie IDs only and cannot match a request naming a person' },
              'found' => { 'or-data-00011' => { 'email' => 'Privacy@FormOnly.example.com', 'rights_url' => 'formonly.example.com/privacy', 'why' => 'its own page' },
                           'ca-1' => { 'email' => 'other@broker1.example.com', 'why' => 'California already gives one that works' },
                           'ca-2' => { 'rights_url' => 'elsewhere.example.com/page', 'why' => 'California already gives an address that works' },
                           'tx-20240002' => { 'rights_url' => 'texasonly.example.com/data-rights-request', 'why' => 'the page it names in its answer' },
                           'or-data-00010' => { 'email' => 'privacy@brandnew.example.com', 'why' => 'dead, so never used' } },
              'same' => { 'or-data-00010' => { 'as' => 'ca-3', 'why' => 'a typo in the name' }, 'tx-20240002' => { 'as' => 'nobody', 'why' => 'no such entry' } } }
    home.join('more.json').write(JSON.generate(fixes))
    data, problems = gathered({ 'ca' => registry_text, 'or' => oregon, 'tx' => texas })
    expect(problems).to eq([])
    brokers = data['brokers']
    expect(brokers['or-data-00010']['same_as']).to eq('ca-3'), '"same" joins two entries the names keep apart'
    expect(brokers['tx-20240001']['same_as']).to eq('ca-3'), 'a later entry with the same name points at the company, never at another duplicate'
    expect(brokers['tx-20240002']).not_to include('same_as'), 'a "same" naming no entry is ignored'
    ready = FDB::Registry.usable(brokers) # gathered left more_list at more.json
    expect([ready['or-data-00011']['email'], ready['or-data-00011']['rights_url']]).to eq(['privacy@formonly.example.com', 'https://formonly.example.com/privacy'])
    expect(ready['ca-1']['email']).to eq('privacy@broker1.example.com'), 'a registry address that works always wins'
    expect(ready['ca-2']['rights_url']).to eq(brokers['ca-2']['rights_url']), 'a page alone does not replace a working address either'
    # A company that answers it cannot match a named person, and names a page, is reached through that page.
    expect([ready['tx-20240002']['email'], FDB::Addresses.form_url(ready['tx-20240002'])]).to eq(['', 'https://texasonly.example.com/data-rights-request'])
    expect(ready).not_to include('or-data-00010')
    # The shipped corrections name real entries and say why.
    shipped, raw = json_of(shipped_more), bundled['brokers']
    %w[found same].each do |group|
      shipped.fetch(group, {}).each do |key, fix|
        expect(raw).to include(key), group + ' names a registry entry'
        expect(fix['name']).to eq(raw[key]['name']), key
        expect(fix['checked']).to match(/\A\d{4}-\d\d-\d\d\z/), key
        expect(FDB::Util.present?(fix['why'])).to be(true), key
      end
    end
    shipped.fetch('found', {}).each do |key, fix|
      expect(FDB::Addresses.clean_email(fix['email'])).to eq(fix.fetch('email', '')), key
      expect(FDB::Util.present?(fix['email']) || FDB::Util.present?(FDB::Addresses.web_address(fix['rights_url']))).to be(true), key + ' gives an address or a page'
    end
    shipped.fetch('same', {}).each_value { |fix| expect(raw).to include(fix['as']) }
  end

  it 'lets current privacy instructions replace a registry contact' do
    brokers = { 'ca-1' => { 'name' => 'Email Broker LLC', 'email' => 'employee@example.com', 'rights_url' => 'https://example.com' },
                'ca-2' => { 'name' => 'Form Broker LLC', 'email' => 'old@example.org', 'rights_url' => 'https://example.org' } }
    write_more({ 'found' => { 'ca-1' => { 'email' => 'privacy@example.com', 'preferred' => true, 'why' => 'current privacy page' },
                              'ca-2' => { 'rights_url' => 'https://example.org/delete', 'preferred' => true, 'why' => 'current deletion form' } } }, 'preferred.json')
    ready = FDB::Registry.usable(brokers)
    expect(ready['ca-1']['email']).to eq('privacy@example.com')
    expect([ready['ca-2']['email'], ready['ca-2']['rights_url']]).to eq(['', 'https://example.org/delete'])
  end

  it 'keeps the brokers it had when a registry is down or nearly empty' do
    good, = gathered({ 'ca' => registry_text, 'or' => oregon, 'tx' => texas })
    down, problems = gathered({ 'ca' => Errno::ECONNREFUSED.new }, good)
    expect(problems.size).to eq(1)
    expect(problems[0]).to include('California')
    expect(down['brokers']).to eq(good['brokers']), 'nothing was lost'
    one = registry_text.split("\n")[0, 2].join("\n") + "\n1,Only One,,https://one.example.com,p@one.example.com,US,https://one.example.com/p\n" # the header spans two lines
    shrunk, problems = gathered({ 'ca' => one }, good, least: 3)
    expect(problems[0]).to include('only 1 brokers')
    expect(shrunk['brokers']).to eq(good['brokers']), 'a registry that suddenly lists one broker is not believed'
    # A hand-supplied file that is nearly empty is not believed either.
    thin, problems = gathered({ 'ca' => registry_text, 'or' => oregon.split("\n")[0] + "\n" }, good, least: 2)
    expect(problems[0]).to include('Oregon')
    expect(thin['brokers']).to eq(good['brokers'])
    # An unchanged registry is not downloaded again, and its brokers stay. The others are left as they were.
    same, problems = gathered({ 'ca' => nil }, good)
    expect([problems, same['brokers']]).to eq([[], good['brokers']])
    expect(@calls.map { |_, known| known['etag'] }).to eq(['"v-ca"']), 'the request says what we already have'
    expect(same['sources']['or']['captured']).to eq(good['sources']['or']['captured'])
  end

  it 'reports in the list file exactly which brokers are new or gone' do
    target, oregon_file = home.join('list.json'), home.join('oregon.csv')
    oregon_file.write(oregon)
    allow(FDB::Registry).to receive(:fetch).and_return([registry_text, { 'etag' => '', 'last_modified' => '' }])
    sources_with('least' => 1)
    FDB::Registry.more_list = home.join('more.json')
    first = FDB::Registry.write_list(target, { 'or' => oregon_file.to_s })
    expect([first['brokers'], first['new'].size, first['gone'], first['listed_twice']]).to eq([32, 32, [], 1])
    before = target.binread
    second = FDB::Registry.write_list(target)
    expect([second['new'], second['gone'], second['line']]).to eq([[], [], 'Broker list: 32 brokers'])
    expect(target.binread).to eq(before), 'an unchanged registry leaves the file byte for byte the same'
    oregon_file.write(oregon.sub('"DATA-00010","Brand New Broker LLC"', '"DATA-00012","Newest Broker Inc"'))
    third = FDB::Registry.write_list(target, { 'or' => oregon_file.to_s })
    expect([third['new'], third['gone'], third['line']]).to eq([['Newest Broker Inc'], ['Brand New Broker LLC'], 'Broker list: 32 brokers, 1 new, 1 gone'])
    expect(target.binread).not_to include("\r\n")
    shown = output_of { expect(FDB::CLI.main(['update-list', target.to_s, '--from', 'zz=nope.csv'])).to eq(1) }
    expect(shown).to include('one of: ca, or, tx')
  end

  it 'needs a name, a way to reach it and evidence for a reported broker' do
    write_more({ 'brokers' => [
      { 'name' => 'Reported Broker Ltd', 'email' => 'privacy@reported.example.com', 'website' => 'reported.example.com', 'evidence' => 'https://news.example.org/reported-sells-data' },
      { 'name' => 'No Evidence Inc', 'email' => 'privacy@noevidence.example.com' },
      { 'name' => 'No Contact Inc', 'evidence' => 'https://news.example.org/x' },
      { 'name' => 'Example Broker 7', 'email' => 'privacy@other.example.com', 'evidence' => 'https://news.example.org/y' }
    ] })
    expect(FDB::Registry.read_more.keys.sort).to eq(%w[more-example-broker-7 more-reported-broker])
    sources_with('least' => 1)
    data, = FDB::Registry.gather(nil, fetcher: ->(_url, _known = nil) { [registry_text, {}] })
    expect(data['brokers']['more-reported-broker']['source']).to eq('reported, with evidence')
    expect(data['brokers']['more-example-broker-7']['same_as']).to eq('ca-7'), 'a report never overrides an official registry'
  end

  it 'names a report it left out, and never drops it silently' do
    write_more({ 'brokers' => [
      { 'name' => 'Prose Evidence Ltd', 'email' => 'privacy@prose.example.com', 'website' => 'prose.example.com', 'evidence' => 'a blog post said it sells data' },
      { 'name' => 'No Name At All', 'email' => 'privacy@noname.example.com', 'website' => 'noname.example.com', 'evidence' => 'https://news.example.org/x' },
      { 'name' => '', 'email' => 'privacy@blank.example.com', 'website' => 'blank.example.com', 'evidence' => 'https://news.example.org/x' },
      { 'name' => 'No Contact Inc', 'evidence' => 'https://news.example.org/x' }
    ] })
    said = ['reported, with evidence: left out Prose Evidence Ltd because its evidence is not a web address',
            'reported, with evidence: left out an unnamed entry because it has no name',
            'reported, with evidence: left out No Contact Inc because it has no way to reach it (no email, rights_url or website)']
    expect(FDB::Registry.read_more.keys).to eq(['more-no-name-at-all'])
    problems = []
    expect(FDB::Registry.read_more(problems).keys).to eq(['more-no-name-at-all'])
    expect(problems).to eq(said)
    sources_with('least' => 1)
    _, gathered_problems = FDB::Registry.gather(nil, fetcher: ->(_url, _known = nil) { [registry_text, {}] })
    expect(gathered_problems).to eq(said), 'a dropped report reaches the update-list output as a problem'
  end

  it 'lets you choose who gets a letter' do
    person
    found = FDB::Roster.find_brokers(state, 'broker 1')
    expect(found['matching']).to eq(11), 'Example Broker 1 and 10 to 19'
    expect(found['brokers'].map { |b| b['status'] }.uniq).to eq(['not asked yet'])
    expect(FDB::Roster.find_brokers(state)['matching']).to eq(30)
    only = FDB::Tracker.prepare(state, 100, 'BROKER 2')
    expect(only.size).to eq(11), 'only names containing the text, whatever the case'
    expect(only.all? { |r| state['brokers'][r['broker']]['name'].include?('Example Broker 2') }).to be(true)
    # Skipping leaves brokers out for good and throws away an unsent letter for them.
    expect(FDB::Roster.skip_brokers(state, 'broker 2')['brokers'].size).to eq(11)
    expect(state['requests'].size).to eq(0), 'the unsent letters are gone'
    rest = FDB::Tracker.prepare(state, 100)
    expect(rest.size).to eq(19)
    expect(rest.any? { |r| state['brokers'][r['broker']]['name'].include?('Example Broker 2') }).to be(false)
    expect(FDB::Roster.find_brokers(state, 'broker 20')['brokers'][0]['status']).to eq('skipped by you')
    # A letter already sent is never thrown away by skipping.
    FDB::Tracker.mark_sent(state, [rest[0]['ref']])
    FDB::Roster.skip_brokers(state, state['brokers'][rest[0]['broker']]['name'])
    expect(state['requests']).to include(rest[0]['ref'])
    FDB::Roster.skip_brokers(state, 'broker 2', true)
    expect(FDB::Tracker.prepare(state, 100).size).to eq(11), 'put back, they get letters again'
    expect { FDB::Roster.skip_brokers(state, '  ') }.to raise_error(FDB::Errors::Oops)
  end
end
