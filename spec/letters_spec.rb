# frozen_string_literal: true

# Letters: each place quotes its own law, and nothing beyond what the law says.
RSpec.describe 'letters' do
  no_id = /attach|enclos|copy of my|identity document/

  # Refused, answered, and refused again: the final notice they get.
  def final_notice(request)
    FDB::Replies.read_reply(state, request['ref'], 'Your request has been denied.')
    FDB::Tracker.mark_sent(state, [request['ref']]) # the answer went out; they refused again
    FDB::Replies.read_reply(state, request['ref'], 'Your request has been denied.')['answer']
  end

  # The time is `stamp` while the block runs.
  def at(stamp)
    allow(FDB::Clock).to receive(:now).and_return(stamp)
    yield
  ensure
    allow(FDB::Clock).to receive(:now).and_call_original
  end

  def form_of(request)
    FDB::Templates.form_text(state['profile'], request['law'], request['ref'])
  end

  def expect_catch_all_last
    expect(FDB::Laws::PLACES.keys.last).to eq('other'), 'the catch-all stays last'
  end

  it 'lists every setup choice under "Where it works"' do
    readme = File.read(File.expand_path('../README.md', __dir__), encoding: 'UTF-8')
    table = readme.split('## Where it works', 2)[1].split('## ', 2)[0]
    rows = table.lines.select { |line| line.start_with?('| ') }.map { |line| line.split('|')[1].strip }
    expect(rows[1..]).to match_array(FDB::Laws::PLACES.values.map(&:first))
  end

  it 'gives each place its own law, and puts no street address in the letter' do
    cites = { 'california' => '1798.105', 'new_jersey' => 'N.J.S.A. 56:8-166.10(a)(3)', 'virginia' => 'section 59.1-577 A 3', 'minnesota' => 'section 325M.14, subdivision 1, paragraph (d)',
              'nebraska' => 'section 87-1107(2)(c)', 'new_hampshire' => 'RSA 507-H:4, I(c)', 'oregon' => 'ORS 646A.574(1)(c)', 'delaware' => 'section 12D-104(a)(3)',
              'montana' => 'MCA 30-14-2808(1)(c)', 'iowa' => 'section 715D.3(1)(b)', 'texas' => 'section 541.051(b)(3)', 'utah' => 'section 13-61-201(2)',
              'indiana' => 'Ind. Code 24-15-3-1(b)(3)', 'kentucky' => 'KRS 367.3615(2)(c)', 'maryland' => 'section 14-4705(b)(4)', 'rhode_island' => 'section 6-48.1-5(e)(2)',
              'colorado' => 'C.R.S. 6-1-1306(1)(d)', 'connecticut' => 'section 42-518(a)(3)', 'tennessee' => 'Tenn. Code Ann. 47-18-3304(a)(2)(C)', 'us_other' => 'my state of residence',
              'quebec' => 'section 28.1', 'canada_other' => 'Principle 4.3.8', 'eu' => 'Article 17(1) of the General Data Protection Regulation',
              'uk' => 'UK General Data Protection Regulation', 'brazil' => 'Law No. 13,709/2018', 'australia' => 'Australian Privacy Principle 7.6', 'new_zealand' => 'Privacy Act 2020',
              'switzerland' => 'Article 30 paragraph 2 letter b', 'mexico' => 'Article 24 of Mexico', 'south_africa' => 'section 11(3)(b)', 'japan' => 'Article 27, paragraph (2)',
              'chile' => 'Law No. 19.628', 'argentina' => 'Law No. 25,326', 'colombia' => 'Law 1581 of 2012', 'ecuador' => 'Organic Law on Personal Data Protection',
              'peru' => 'Law No. 29733', 'uruguay' => 'Law No. 18,331', 'israel' => 'section 17F(b)', 'india' => 'your privacy policy', 'turkey' => '6698 sayılı', 'other' => 'your privacy policy' }
    cites.each do |place, cite|
      fresh = { 'profile' => nil, 'brokers' => {}, 'requests' => {} }
      FDB::Person.set_profile(fresh, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', place)
      FDB::Roster.add_broker(fresh, 'Example Broker', 'privacy@broker.example.com')
      request = FDB::Tracker.prepare(fresh)[0]
      expect(request['body']).to include(cite), place
      expect(request['body']).to include('This is my own request')
      expect(request['body']).to include('Full legal name: Avery Exampleton')
      expect(request['body']).to include('Location (no street address): Sampleville, CA, USA')
      expect(request['subject']).to include(request['ref'])
      expect(File.exist?(request['draft'])).to be(true)
    end
    expect(FDB::Laws::PLACES.values.map(&:last).uniq.sort).to eq(FDB::Laws::LAW_TEXT.keys.sort), 'every place has a letter'
    expect(FDB::Laws::LAW_TEXT.keys.sort).to eq((FDB::Laws::DEADLINE_DAYS.keys & FDB::Laws::REGULATOR.keys & FDB::Laws::LAW_NAME.keys).sort)
  end

  # Issue 53: a draft written as quoted-printable broke its long lines with "=", and a mail program that misread those
  # breaks showed "eras=re" and "=rticle". A draft is plain text, so every program shows each sentence whole.
  it 'writes a draft that opens as plain text in any mail program' do
    FDB::Person.set_profile(state, 'Zoë Exampleton', 'zoe@example.com', 'Sampleville', '', 'Germany', 'eu')
    FDB::Roster.add_broker(state, 'Example Broker', 'privacy@broker.example.com')
    request = FDB::Tracker.prepare(state)[0]
    raw = File.binread(request['draft'])
    expect(raw).to include(FDB::Laws::LAW_TEXT[FDB::Laws::PLACES['eu'][1]].b)
    expect(raw).to include('Full legal name: Zoë Exampleton'.b)
    expect(FDB::Mime.parse(raw).content.sub(/\n+\z/, '')).to eq(request['body'])
  end

  it 'keeps the optional parts of a location independent in letters' do
    profile = { 'name' => 'Avery Exampleton', 'email' => 'avery@example.com' }
    expect(FDB::Templates.details(profile).any? { |line| line.start_with?('  Location') }).to be(false)
    [[{ 'country' => 'Singapore' }, 'Singapore'], [{ 'city' => 'Truro', 'region' => 'Cornwall', 'country' => 'UK' }, 'Truro, Cornwall, UK'],
     [{ 'city' => '横浜市', 'country' => '日本' }, '横浜市, 日本']].each do |fields, expected|
      expect(FDB::Templates.details(profile.merge(fields)).last).to eq('  Location (no street address): ' + expected)
    end
  end

  it 'never threatens a complaint for a request with no law behind it' do
    request = sent_request('other')
    FDB::Replies.read_reply(state, request['ref'], 'Your request has been denied.')
    FDB::Tracker.mark_sent(state, [request['ref']])
    again = FDB::Replies.read_reply(state, request['ref'], 'Your request has been denied.')
    expect(again['answer']).to be_nil
    expect(again['meaning']).to include('no complaint route configured')
  end

  it 'gives Brazil its own law, and claims no deadline the law does not set' do
    expect(FDB::Laws::PLACES['brazil']).to eq(%w[Brazil lgpd])
    expect_catch_all_last
    request = sent_request('brazil')
    ['item IV', 'item VI', 'item IX', 'item VII', 'paragraph 2 of Article 18'].each { |words| expect(request['body']).to include(words) }
    expect(request['body']).not_to match(/within \d+ days|fifteen days|15 days/), 'the law fixes no time for deletion, so the letter claims none'
    expect(final_notice(request)['body']).to include('Agência Nacional de Proteção de Dados (ANPD)')
    expect(FDB::Laws::REGULATOR['lgpd'][1]).to include('gov.br/anpd')
    expect(FDB::Laws::REGULATOR['gdpr'][1]).to include('edpb.europa.eu')
  end

  it 'cites the current provisions and regulators for the UK, the EU and Quebec' do
    uk = sent_request('uk')
    ['UK General Data Protection Regulation', 'Data Protection Act 2018', 'Article 17(1)', 'Article 21(1) and 21(2)', 'Articles 12(3) and 12A', 'Article 19', 'Article 17(2)'].each do |words|
      expect(uk['body']).to include(words)
    end
    expect(uk['body']).not_to include('within one month of receipt')
    notice = final_notice(uk)
    expect(notice['body']).to include("Information Commission's Office (ICO)")
    expect(notice['body']).not_to include('Information Commissioner')
    expect(FDB::Laws::REGULATOR['uk_gdpr'][1]).to include('section 164A')
    expect(FDB::Laws::REGULATOR['uk_gdpr'][1]).to include('ico.org.uk/make-a-complaint/data-protection-complaints/')
    eu = sent_request('eu')
    expect(eu['body']).to include('Article 19 requires you to communicate erasure to each recipient')
    expect(eu['body']).to include('Article 17(2) requires reasonable steps to inform other controllers if you made the data public')
    quebec = sent_request('quebec')
    ['section 28.1', 'section 28', 'section 32'].each { |words| expect(quebec['body']).to include(words) }
    expect(quebec['body']).not_to include('sections 28 and 30')
    expect(FDB::Laws::REGULATOR['quebec'][1]).to include('sections 42 and 43')
    expect(FDB::Laws::REGULATOR['quebec'][1]).to include('CAI_FO_Rev_Examen_Mesentente.pdf')
    expect(FDB::Laws::REGULATOR['quebec'][1]).not_to include('CAI_FO_Plainte_Citoyen.pdf')
  end

  it 'quotes for Australia the rights it has, and claims no right to erasure it lacks' do
    expect(FDB::Laws::PLACES['australia']).to eq(%w[Australia au_privacy])
    expect_catch_all_last
    request = sent_request('australia')
    ['Privacy Act 1988 (Cth)', 'APP 7.7', 'free of charge', 'source of my personal information', 'section 6D(4)', 'APP 11.2', 'section 5B'].each { |words| expect(request['body']).to include(words) }
    expect(request['body'].downcase).not_to match(/right to (erasure|be forgotten|deletion)/), 'Australian law gives no general right to erasure, so the letter claims none'
    expect(FDB::Laws::DEADLINE_DAYS['au_privacy']).to eq(30)
    expect(final_notice(request)['body']).to include('Office of the Australian Information Commissioner (OAIC)')
    expect(FDB::Laws::REGULATOR['au_privacy'][1]).to include('oaic.gov.au/privacy/privacy-complaints')
    FDB::Person.set_profile(state, 'Sample Person', 'sample@example.com', 'Town', '', '', 'australia')
    steps = FDB::Person.more(state)
    expect(steps.any? { |step| step.include?('donotcall.gov.au') } && steps.any? { |step| step.include?('idcare.org') }).to be(true)
    expect(steps.none? { |step| step.include?('National Do Not Call Registry') || step.include?('FTC') }).to be(true), 'no US advice for Australians'
  end

  it 'asks for access in New Zealand, and claims no right to erasure it lacks' do
    expect(FDB::Laws::PLACES['new_zealand']).to eq(['New Zealand', 'nz_privacy'])
    expect_catch_all_last
    request = sent_request('new_zealand')
    ['Privacy Act 2020', 'principle 6(1) in section 22', 'Section 44(1)', 'not later than 20 working days', 'IPP 3A(1)', 'section 25A', 'IPP 11(1)', 'IPP 9', 'section 4(1)(b)', 'section 4(3)(b)'].each do |words|
      expect(request['body']).to include(words)
    end
    expect(request['body'].downcase).not_to match(/right to (erasure|be forgotten|deletion)/), 'New Zealand law gives no general right to erasure, so the letter claims none'
    expect(request['body']).not_to include('General Data Protection Regulation')
    expect(request['body']).not_to include('Privacy Act 1988'), 'New Zealand is not Australia'
    expect(request['body'].downcase).not_to match(/free of charge|without charge/), 'section 66 lets a private sector agency charge for making information available'
    ['section 74(1)(a)', '30 working days', '69(4)(a)'].each { |words| expect(FDB::Laws::REGULATOR['nz_privacy'][1]).to include(words) }
    expect(FDB::Tracker.first_wait('nz_privacy', 1_797_292_800)).to eq(57) # December 2026
    expect(FDB::Tracker.first_wait('nz_privacy', 1_780_272_000)).to eq(35) # June 2026
    expect(final_notice(request)['body']).to include('Office of the Privacy Commissioner')
    expect(FDB::Laws::REGULATOR['nz_privacy'][1]).to include('privacy.org.nz/your-rights/making-a-complaint-to-the-privacy-commissioner')
    FDB::Person.set_profile(state, 'Sample Person', 'sample@example.com', 'Town', '', '', 'new_zealand')
    steps = FDB::Person.more(state)
    expect(['marketing.org.nz', 'ncsc.govt.nz', 'Schedule 8'].all? { |words| steps.any? { |step| step.include?(words) } }).to be(true)
    expect(steps.none? { |step| ['donotcall.gov.au', 'oaic.gov.au', 'FTC'].any? { |words| step.include?(words) } }).to be(true), 'no Australian or US advice for New Zealanders'
  end

  it 'quotes their own law for Switzerland and Mexico, and the GDPR for the whole EEA' do
    expect([FDB::Laws::PLACES['switzerland'], FDB::Laws::PLACES['mexico']]).to eq([%w[Switzerland fadp], %w[Mexico lfpdppp]])
    expect_catch_all_last
    expect(%w[Norway Iceland Liechtenstein].all? { |country| FDB::Laws::PLACES['eu'][0].include?(country) }).to be(true), 'the GDPR applies in the whole EEA'
    swiss = sent_request('switzerland')
    ['Federal Act on Data Protection', 'Article 30 paragraph 2 letter b', 'Article 32 paragraph 2', 'Article 25 paragraph 6', 'within 30 days', 'Article 3'].each { |words| expect(swiss['body']).to include(words) }
    expect(swiss['body']).not_to include('General Data Protection Regulation'), 'Swiss law is the FADP, not the GDPR'
    expect(FDB::Laws::REGULATOR['fadp'][1]).to include('edoeb.admin.ch/en/report-form-data-subjects')
    mexico = sent_request('mexico')
    ['Article 24', 'Article 7', 'twenty business days', 'fifteen business days', 'Article 34', 'Article 28'].each { |words| expect(mexico['body']).to include(words) }
    expect(mexico['body']).not_to match(/\b(20|twenty|15|fifteen) days/), 'the law counts business days (Article 2), so the letter never says plain days'
    expect(mexico['body'].downcase).not_to match(/attach|enclos|copy of my (id|passport)/), 'the letter offers no identity document; the company has to ask'
    expect(mexico['body']).not_to include('INAI'), "the 2025 law gave the INAI's role to the Secretaría"
    expect(mexico['body']).not_to include('General Data Protection Regulation')
    expect(final_notice(mexico)['body']).to include('Secretaría Anticorrupción y Buen Gobierno')
    expect([FDB::Laws::DEADLINE_DAYS['fadp'], FDB::Laws::DEADLINE_DAYS['lfpdppp']]).to eq([30, 30])
  end

  it 'quotes for South Africa and Japan the rights they have, and no deadline their law does not set' do
    expect([FDB::Laws::PLACES['south_africa'], FDB::Laws::PLACES['japan']]).to eq([['South Africa', 'popia'], %w[Japan appi]])
    expect_catch_all_last
    south_africa = sent_request('south_africa')
    ['Protection of Personal Information Act, 2013', 'section 11(3)(b)', 'section 11(4)', 'section 11(2)(b)', 'section 24(1)', 'as soon as reasonably practicable'].each do |words|
      expect(south_africa['body']).to include(words)
    end
    japan = sent_request('japan')
    ['Act No. 57 of 2003', 'Article 27, paragraph (2)', 'Article 35, paragraph (5)', 'without delay', 'Article 37'].each { |words| expect(japan['body']).to include(words) }
    [south_africa['body'], japan['body']].each do |body|
      expect(body).not_to match(/within (one month|\d+ days)/), 'neither law fixes a number of days, so neither letter claims one'
      expect(body).not_to include('General Data Protection Regulation')
    end
    expect(FDB::Laws::REGULATOR['popia'][1]).to include('eservices.inforegulator.org.za')
    expect(FDB::Laws::REGULATOR['appi'][1]).to include('two weeks'), 'Article 39: a court case can start two weeks after the request arrives'
  end

  it 'quotes each South American country\'s own law, and never offers an ID' do
    { 'argentina' => ['Law No. 25,326', 'Article 27, paragraph 3', 'Article 16', 'five business days', 'Decree 1558/2001'],
      'colombia' => ['Law 1581 of 2012', 'Decree 1377 of 2013', 'Article 15', 'fifteen business days', 'letters b) and c)'],
      'ecuador' => ['Organic Law on Personal Data Protection', 'Article 16, item 2', 'Article 15, item 6', 'fifteen days', 'Article 12, item 6'],
      'peru' => ['Law No. 29733', 'Article 26.5', '016-2024-JUS', 'ten business days', 'Article 21'],
      'uruguay' => ['Law No. 18,331', 'Article 21', 'Article 15', 'five business days'] }.each do |place, words|
      body = sent_request(place)['body']
      words.each { |word| expect(body).to include(word), place }
      expect(body).not_to include('General Data Protection Regulation'), place
      expect(body.downcase).not_to match(/attach|enclos|copy of my|identity document/), place + ': the letter offers no identity document'
    end
    %w[argentina uruguay].each do |place|
      expect(sent_request(place)['body']).not_to include('Article 14'), 'access under Article 14 needs an identity document first, so the letter does not ask for it'
    end
    { 'ley_25326' => 'denunciar-incumplimientos', 'ley_1581' => 'contactenos@sic.gov.co', 'lopdp_ec' => 'servicios.spdp.gob.ec/denuncia',
      'ley_29733' => 'Article 63', 'ley_18331' => 'denuncias-unidad-reguladora' }.each do |law, route|
      expect(FDB::Laws::REGULATOR[law][1]).to include(route), law
    end
  end

  it 'quotes for Chile the law in force, and for Israel the direct-mailing demand' do
    expect([FDB::Laws::PLACES['chile'], FDB::Laws::PLACES['israel']]).to eq([%w[Chile ley_19628], %w[Israel il_privacy]])
    expect_catch_all_last
    chile = sent_request('chile')
    ['Law No. 19.628', 'Article 12', 'commercial communications', 'Article 3', 'Article 4', 'free of charge', 'two business days'].each { |words| expect(chile['body']).to include(words) }
    expect(chile['body']).not_to include('21.719'), 'Law 21.855 moved the new law to 15 October 2027; the letter quotes the law in force'
    expect(FDB::Laws::REGULATOR['ley_19628'][1]).to include('15 October 2027')
    israel = sent_request('israel')
    ['5741-1981', 'section 17F(b)', 'section 17F(c)', 'section 17F(e)', '30 days', 'section 13(b)', 'section 17B1(a)(2)'].each { |words| expect(israel['body']).to include(words) }
    expect(israel['body']).not_to include('section 14'), 'section 14 needs the data to have been seen under section 13 first'
    expect(FDB::Laws::REGULATOR['il_privacy'][1]).to include('ppa@justice.gov.il')
    [chile['body'], israel['body']].each { |body| expect(body).not_to include('General Data Protection Regulation') }
  end

  it 'starts the Paraguay law at local commencement, and keeps earlier requests on the privacy policy' do
    start = Time.utc(2027, 11, 27, 3).to_i
    before = nil
    at(start - 1) do
      before = sent_request('paraguay')
      expect(before['law']).to eq('policy')
      expect(before['body']).to include('your privacy policy')
      expect(before['subject'] + before['body']).not_to include('7593')
    end
    at(start) do
      letter = FDB::Tracker.prepare(state, 1)[0]
      expect(letter['law']).to eq('ley_7593')
      [letter['body'], form_of(letter)].each do |body|
        ['Article 26', 'Article 30', 'Article 31', 'fifteen business days', 'thirty calendar days'].each { |phrase| expect(body).to include(phrase) }
      end
      expect(before['law']).to eq('policy')
      expect(FDB::Laws::REGULATOR[before['law']][0]).to eq('')
      reply = FDB::Replies.read_reply(state, letter['ref'], 'Your request has been denied.')
      expect(reply['meaning']).to include('Article 51')
      expect(reply['meaning']).to include('fifteen business days')
    end
    expect(FDB::Laws::PLACES['guyana'][1]).to eq('policy')
  end

  it 'switches letters and forms for India at midnight in India' do
    expect(FDB::Laws::PLACES['india']).to eq(%w[India dpdp])
    start = Time.utc(2027, 5, 12, 18, 30).to_i
    request = nil
    at(start - 1) do
      request = sent_request('india')
      [request['body'], form_of(request)].each do |text|
        expect(text).to include('Under your privacy policy')
        expect(text).to include('stop sharing it and confirm in writing')
        expect(text).not_to include('section 12')
      end
      expect(request['subject']).not_to include('Digital Personal Data Protection Act')
      notice = final_notice(request)
      expect(notice['body']).to include('grievance officer')
      expect(notice['body']).not_to include('Data Protection Board')
    end
    at(start) do
      letter = FDB::Tracker.prepare(state, 1)[0]
      [letter['body'], form_of(letter)].each do |text|
        ['Digital Personal Data Protection Act, 2023', 'section 12(1)', 'section 12(3)', 'section 6(4)', 'section 8(7)', 'section 7(a)', 'section 11',
         'previously consented', 'specified purpose', 'comply with the law'].each { |words| expect(text).to include(words) }
        expect(text.downcase).not_to match(/within (one month|\d+ days)|thirty days|ninety days|identity document/)
      end
      expect(request['body']).not_to include('section 12'), 'a sent letter stays as sent'
    end
    expect(FDB::Laws::DEADLINE_DAYS['dpdp']).to eq(30)
    officer, advice = FDB::Laws::REGULATOR['dpdp']
    expect(officer).to include('grievance officer')
    ['13 May 2027', 'section 13(3)', 'rule 14(3)', 'ninety days', 'Data Protection Board of India', 'dpbi.gov.in'].each { |words| expect(advice).to include(words) }
  end

  it 'uses the local rights and complaint routes for Asia-Pacific requests' do
    [['south_korea', ['Article 37(1)', 'withdraw', 'without delay', 'exception'], 'KISA', 'pipc.go.kr'],
     ['singapore', ['section 16', 'deemed consent', 'section 25', 'section 4(5)', 'voluntarily'], 'PDPC', 'pdpc.gov.sg'],
     ['hong_kong', ['section 35G', 'section 35L', 'notify', 'without charge', 'privacy policy'], 'PCPD', 'pcpd.org.hk'],
     ['taiwan', ['Article 20', 'Articles 3 and 11', 'Article 13', 'up to 30 days', 'written reasons'], 'Taiwan', 'pdpc.gov.tw']].each do |place, phrases, contact, site|
      request = sent_request(place)
      form = form_of(request)
      phrases.each do |phrase|
        expect(request['body']).to include(phrase), place
        expect(form).to include(phrase), place
      end
      expect(form).not_to include('30 days'), place unless place == 'taiwan'
      expect(request['due_at'] - request['sent_at']).to eq(30 * FDB::Clock::DAY)
      authority, instructions = FDB::Laws::REGULATOR[request['law']]
      expect(authority).to include(contact)
      expect(instructions).to include(site)
    end
  end

  it 'writes requests for the Western Balkans, Ukraine and Moldova' do
    transition = Time.utc(2027, 3, 18, 23).to_i
    [['albania', 'Article 19(2)', 'Article 15(2)', 'idp.al'], ['bosnia_herzegovina', 'Article 23', 'Article 19', 'azlp.ba'],
     ['kosovo', 'Article 21', 'Article 16', 'aip.rks-gov.net'], ['montenegro', 'Article 15', 'Article 44', 'azlp.me'],
     ['north_macedonia', 'Article 96', 'explicit consent', 'azlp.mk'], ['serbia', 'Article 37', 'Article 30', 'poverenik.rs'],
     ['ukraine', 'Article 8(2)(5)', 'Article 8(2)(6)', 'ombudsman.gov.ua'], ['moldova', 'Article 21', 'Article 17', 'datepersonale.md']].each do |place, objection, erasure, site|
      at(transition - 1) do
        request = sent_request(place)
        form = form_of(request)
        [objection, erasure].each do |phrase|
          expect(request['body']).to include(phrase), place
          expect(form).to include(phrase), place
        end
        expect(FDB::Laws::REGULATOR[request['law']][1]).to include(site)
      end
    end
    at(transition) do
      expect(FDB::Laws.request_text('me_pdpl')).to eq(FDB::Laws::LAW_TEXT['policy'])
      expect(FDB::Laws.request_text('al_124')).to include('Article 15(2)')
    end
  end

  it 'writes letters and reminders for Central America and the Caribbean' do
    [['costa_rica', 'Article 7', 'five business days', 30, 'PRODHAB'], ['el_salvador', 'Article 12', 'Article 10', 30, 'ACE'],
     ['nicaragua', 'Article 25', 'Article 26', 30, 'Dirección'], ['panama', 'Article 15', 'cancellation', 30, 'ANTAI'],
     ['dominican_republic', 'Article 71', 'removal or blocking', 30, 'court'], ['jamaica', 'section 10', 'existing customer', 30, 'Information Commissioner'],
     ['barbados', 'section 17(1)', '21-day period', 21, 'Data Protection Commissioner'], ['bahamas', 'section 11', 'within 40 days', 40, 'Data Protection Commissioner']].each do |place, cite, scope, days, route|
      request = sent_request(place)
      expect(request['body']).to include(cite), place
      expect(form_of(request)).to include(scope), place
      expect(request['due_at'] - request['sent_at']).to eq(days * FDB::Clock::DAY), place
      expect(FDB::Laws::REGULATOR[request['law']][0]).to include(route), place
      expect(FDB::Laws::REGULATOR[request['law']][1]).to include('https://'), place
    end
  end

  # Each US state with its own privacy law: what the letter must quote, what it must not, how long the company has, and
  # where a refusal is reported. `may_skip_auth` marks the states whose law lets an opt-out go without authentication.
  others = ['California', 'New Jersey', 'Virginia', 'General Data Protection Regulation']
  [
    { place: 'new_jersey', name: 'New Jersey', law: 'njdpa', days: 45, absent: ['General Data Protection Regulation', 'California', 'sharing my'],
      words: ['P.L.2023, c.266', 'N.J.S.A. 56:8-166.4 et seq.', 'New Jersey Data Privacy Act', '56:8-166.10(a)(3)', 'delete personal data concerning me', '56:8-166.10(a)(5)',
              'targeted advertising, the sale of personal data, and profiling', '56:8-166.7(a)', 'within 45 days', '56:8-166.7(d)', 'free of charge', '56:8-166.7(c)', 'how to appeal',
              '56:8-166.7(e)', 'not required to authenticate an opt-out request', '56:8-166.10(b)', '56:8-166.5(b)'],
      office: 'New Jersey Division of Consumer Affairs', advice: ['56:8-166.19', 'njconsumeraffairs.gov/Pages/Consumer-Complaints.aspx', '56:8-166.7(f)'] },
    { place: 'virginia', name: 'Virginia', law: 'vcdpa', days: 45, absent: ['New Jersey', 'California', 'not required to authenticate'],
      words: ['Consumer Data Protection Act', 'Chapter 53 of Title 59.1 of the Code of Virginia', 'section 59.1-577 A 3', 'personal data provided by or obtained about me',
              'section 59.1-577 A 5', 'targeted advertising, the sale of personal data, and profiling', '59.1-577 B 1', 'within 45 days of receipt', 'section 59.1-577 B 3',
              'free of charge', 'section 59.1-577 B 2', 'how to appeal', 'section 59.1-577 B 5', 'section 59.1-576 A', 'over 50 percent of gross revenue'],
      office: 'Office of the Attorney General of Virginia', advice: ['section 59.1-584 A', 'section 59.1-584 E', 'oag.state.va.us/consumercomplaintform/start', 'section 59.1-577 C'] },
    { place: 'minnesota', name: 'Minnesota', law: 'mncdpa', days: 45, absent: others,
      words: ['Minnesota Consumer Data Privacy Act', 'sections 325M.10 to 325M.21', 'section 325M.14, subdivision 1, paragraph (d)', 'delete personal data concerning me', 'paragraph (f)',
              'targeted advertising, the sale of personal data, and profiling', 'paragraph (h)', 'specific third parties', 'within 45 days of receipt', 'as soon as feasibly possible',
              'free of charge', 'how to appeal', 'not required to authenticate an opt-out request', 'paragraph (k)', 'over 25 percent of gross revenue'],
      office: 'Minnesota Attorney General', advice: ['section 325M.20, paragraph (b)', 'private right of action', 'ag.state.mn.us/Data-Privacy/Complaint/', 'subdivision 5, paragraph (d)'] },
    { place: 'nebraska', name: 'Nebraska', law: 'ndpa', days: 45, absent: others + ['not required to authenticate'],
      words: ['Data Privacy Act', 'sections 87-1101 to 87-1130', 'section 87-1107(2)(c)', 'personal data provided by or obtained about me', 'section 87-1107(2)(e)',
              'targeted advertising, the sale of personal data, and profiling', '87-1108(2)', 'within forty-five days', 'section 87-1108(4)', 'free of charge', 'section 87-1108(3)',
              'how to appeal', 'section 87-1108(6)', 'section 87-1103(1)', 'Small Business Act'],
      office: 'Nebraska Attorney General', advice: ['section 87-1119', 'section 87-1125', 'protectthegoodlife.nebraska.gov/data-privacy-homepage', 'section 87-1109(4)'] },
    { place: 'new_hampshire', name: 'New Hampshire', law: 'nh_507h', days: 45, absent: others,
      words: ['RSA chapter 507-H', 'RSA 507-H:4, I(c)', 'personal data provided by, or obtained about, me', 'RSA 507-H:4, I(e)', 'solely automated decisions', 'RSA 507-H:4, III(a)',
              'not later than 45 days', 'RSA 507-H:4, III(c)', 'twelve-month period', 'RSA 507-H:4, III(b)', 'how to appeal', 'not required to authenticate an opt-out request',
              'RSA 507-H:4, III(e)', 'RSA 507-H:2, I(b)', '10,000 unique consumers'],
      office: 'New Hampshire Attorney General', advice: ['RSA 507-H:11, I', 'RSA 507-H:11, IV', 'doj.nh.gov/citizens/consumer-protection-antitrust-bureau/consumer-complaints', 'RSA 507-H:4, IV'] },
    { place: 'oregon', name: 'Oregon', law: 'ocpa', days: 45, absent: others,
      words: ['Oregon Consumer Privacy Act', 'ORS 646A.570 to 646A.589', 'ORS 646A.574(1)(c)', 'personal data you obtained from another source and derived data', 'ORS 646A.574(1)(d)',
              'targeted advertising, selling the personal data, and profiling', 'ORS 646A.576(5)(a)', 'not later than 45 days', 'ORS 646A.576(5)(c)', 'without charge', 'ORS 646A.576(5)(b)',
              'instructions for appealing', 'ORS 646A.576(5)(e)', 'without requiring authentication', 'ORS 646A.576(7)', 'ORS 646A.572(1)(a)(B)', '25 percent or more'],
      office: 'Oregon Department of Justice', advice: ['ORS 646A.589(7)', 'private right of action', 'doj.state.or.us/consumer-protection/id-theft-data-breaches/privacy/', 'ORS 646A.576(6)(d)'] },
    { place: 'delaware', name: 'Delaware', law: 'dpdpa', days: 45, absent: others,
      words: ['solely-automated decisions', 'Delaware Personal Data Privacy Act', 'chapter 12D of title 6', 'section 12D-104(a)(3)', 'personal data provided by, or obtained about, me',
              'section 12D-104(a)(6)', 'targeted advertising, the sale of personal data, and profiling', '12D-104(c)(1)', 'not later than 45 days', 'section 12D-104(c)(3)', '12-month period',
              'section 12D-104(c)(2)', 'how to appeal', 'not required to authenticate an opt-out request', 'section 12D-104(c)(5)', 'section 12D-103(a)(2)', '5,000 from 1 January 2027'],
      office: 'Delaware Department of Justice', advice: ['section 12D-111(a)', 'section 12D-111(d)', 'attorneygeneral.delaware.gov/fraud/privacy-complaint-form/', 'section 12D-104(d)'] },
    { place: 'montana', name: 'Montana', law: 'mcdpa', days: 45, absent: others,
      words: ['Consumer Data Privacy Act', 'Title 30, chapter 14, part 28', 'MCA 30-14-2808(1)(c)', 'delete personal data about me', 'MCA 30-14-2808(1)(e)',
              'targeted advertising, the sale of my personal data, and profiling', 'MCA 30-14-2808(4)(a)', 'not later than 45 days', 'MCA 30-14-2808(4)(c)', '12-month period',
              'MCA 30-14-2808(4)(b)', 'how to appeal', 'not be required to authenticate an opt-out request', 'MCA 30-14-2808(4)(e)', 'MCA 30-14-2803(1)', '15,000 consumers'],
      office: 'Montana Office of Consumer Protection', advice: ['MCA 30-14-2817(1)', 'MCA 30-14-2817(5)', 'dojmt.gov/office-of-consumer-protection/montana-consumer-data-privacy/', 'MCA 30-14-2808(5)'] },
    { place: 'iowa', name: 'Iowa', law: 'icdpa', days: 90, absent: others + ['not required to authenticate'],
      words: ['Iowa Code chapter 715D', 'section 715D.3(1)(b)', 'personal data provided by me', 'under your own privacy policy', 'section 715D.3(1)(d)', 'opt out of the sale of personal data',
              '715D.3(2)(a)', 'within ninety days', 'section 715D.3(2)(c)', 'free of charge', 'section 715D.3(2)(b)', 'section 715D.3(3)', 'section 715D.2(1)', 'over fifty percent'],
      office: 'Iowa Attorney General', advice: ['section 715D.8(1)', 'section 715D.8(4)', 'iowaattorneygeneral.gov/for-consumers/file-a-consumer-complaint/complaint-form', 'section 715D.3(3)'] },
    { place: 'texas', name: 'Texas', law: 'tx_541', days: 45, absent: others + ['not required to authenticate'],
      words: ['chapter 541 of the Texas Business and Commerce Code', 'section 541.051(b)(3)', 'personal data provided by or obtained about me', 'section 541.051(b)(5)',
              'targeted advertising, the sale of personal data, and profiling', '541.052(b)', 'the 45th day', 'section 541.052(d)', 'free of charge', 'section 541.052(c)', 'how to appeal',
              'section 541.052(f)', 'section 541.002(a)', 'Small Business Administration'],
      office: 'Texas Attorney General', advice: ['section 541.151', 'section 541.156', 'texasattorneygeneral.gov/consumer-protection/file-consumer-complaint', 'section 541.053(d)'] },
    { place: 'utah', name: 'Utah', law: 'ucpa', days: 45, absent: others + ['not required to authenticate'],
      words: ['Utah Consumer Privacy Act', 'Title 13, Chapter 61', 'section 13-61-201(2)', 'personal data that I provided to you', 'under your own privacy policy', 'section 13-61-201(5)',
              'targeted advertising and the sale of personal data', '13-61-203(2)', 'within 45 days', 'section 13-61-203(4)(a)', 'section 13-61-203(3)', 'section 13-61-102(1)', '$25,000,000'],
      office: 'Utah Division of Consumer Protection', advice: ['section 13-61-401(2)(a)', 'section 13-61-402(1)', 'section 13-61-305', 'commerce.utah.gov/dcp/ucpa/'] },
    { place: 'indiana', name: 'Indiana', law: 'in_cdp', days: 45, absent: others + ['not required to authenticate'],
      words: ['article 24-15, Consumer Data Protection', 'Ind. Code 24-15-3-1(b)(3)', 'personal data provided by or obtained about me', 'Ind. Code 24-15-3-1(b)(5)',
              'targeted advertising, the sale of personal data, and profiling', '24-15-3-1(c)(1)', 'forty-five (45) days', 'Ind. Code 24-15-3-1(c)(3)', 'one time annually',
              'Ind. Code 24-15-3-1(c)(2)', 'how to appeal', 'Ind. Code 24-15-3-1(c)(5)', 'Ind. Code 24-15-1-1(a)', 'fifty percent (50%)'],
      office: 'Indiana Attorney General', advice: ['Ind. Code 24-15-10-1', 'Ind. Code 24-15-10-4', 'in.gov/attorneygeneral/consumer-protection-division/file-a-complaint/', 'Ind. Code 24-15-3-1(d)'] },
    { place: 'kentucky', name: 'Kentucky', law: 'ky_cdpa', days: 45, absent: others + ['not required to authenticate'],
      words: ['KRS 367.3611 to 367.3629', 'KRS 367.3615(2)(c)', 'personal data provided by or obtained about me', 'KRS 367.3615(2)(e)', 'targeted advertising, the sale of personal data, and profiling',
              'KRS 367.3615(3)(a)', 'forty-five (45) days', 'KRS 367.3615(3)(c)', 'twice annually', 'KRS 367.3615(3)(b)', 'how to appeal', 'KRS 367.3615(3)(e)', 'KRS 367.3613(1)', 'fifty percent (50%)'],
      office: 'Kentucky Attorney General', advice: ['KRS 367.3627(1)', 'KRS 367.3627(4)', 'ag.ky.gov/Resources/Consumer-Resources/Consumers/Pages/Consumer-Complaints.aspx', 'KRS 367.3615(4)'] },
    { place: 'maryland', name: 'Maryland', law: 'modpa', days: 45, absent: others,
      words: ['Maryland Online Data Privacy Act of 2024', 'Title 14, Subtitle 47', 'section 14-4705(b)(4)', 'personal data provided by, or obtained about, me', 'section 14-4705(b)(7)',
              'solely automated decisions', '14-4705(e)(2)', 'not later than 45 days', 'section 14-4705(e)(4)', '12-month period', 'section 14-4705(e)(3)', 'how to appeal',
              'may not be required to authenticate an opt-out request', 'section 14-4705(e)(7)', 'section 14-4702', '20% of its gross revenue'],
      office: "Maryland Attorney General's Consumer Protection Division",
      advice: ['section 14-4713(a)', 'unfair, abusive, or deceptive trade practice', 'oag.maryland.gov/i-need-to/Pages/business-complaints.aspx', 'section 14-4705(f)(4)'] },
    { place: 'rhode_island', name: 'Rhode Island', law: 'ri_dtppa', days: 45, absent: others,
      words: ['Rhode Island Data Transparency and Privacy Protection Act', 'chapter 6-48.1', 'a "customer"', 'section 6-48.1-5(e)(2)', 'personal data provided by, or obtained about, me',
              'section 6-48.1-5(e)(4)', 'solely automated decisions', '6-48.1-6(b)(1)', 'forty-five (45) days', 'section 6-48.1-6(b)(3)', 'twelve-month period', 'section 6-48.1-6(b)(2)',
              'how to appeal', 'not be required to authenticate an opt-out request', 'section 6-48.1-6(b)(5)', 'section 6-48.1-5(a)', 'twenty percent (20%)'],
      office: 'Rhode Island Attorney General', advice: ['section 6-48.1-8(b)', 'section 6-48.1-8(c)', 'riag.ri.gov/forms/consumer-complaint', 'section 6-48.1-6(b)(6)'] },
    { place: 'colorado', name: 'Colorado', law: 'cpa', days: 45, absent: others + ['not required to authenticate'],
      words: ['Colorado Privacy Act', 'C.R.S. 6-1-1301 to 6-1-1314', 'C.R.S. 6-1-1306(1)(d)', 'delete personal data concerning me', 'C.R.S. 6-1-1306(1)(a)',
              'targeted advertising, the sale of personal data, and profiling', '6-1-1306(2)(a)', 'within forty-five days', 'C.R.S. 6-1-1306(2)(c)', 'twelve-month period',
              'C.R.S. 6-1-1306(2)(b)', 'how to appeal', 'C.R.S. 6-1-1304(1)(a)(I)(B)', 'twenty-five thousand consumers'],
      office: 'Colorado Attorney General', advice: ['C.R.S. 6-1-1311(1)(a)', 'C.R.S. 6-1-1311(1)(b)', 'coag.gov/file-complaint/', 'C.R.S. 6-1-1306(3)(c)'] },
    { place: 'connecticut', name: 'Connecticut', law: 'ctdpa', days: 45, absent: others,
      words: ['Connecticut Data Privacy Act', 'sections 42-515 to 42-526', 'section 42-518(a)(3)', 'personal data provided by, or obtained about, me', 'section 42-518(a)(5)',
              'any automated decision', '42-518(c)(1)', 'forty-five days', 'section 42-518(c)(3)', 'twelve-month period', 'section 42-518(c)(2)', 'how to appeal',
              'not be required to authenticate an opt-out request', 'section 42-518(c)(5)', 'section 42-516(3)', "offers consumers' personal data for sale"],
      office: 'Connecticut Attorney General', advice: ['section 42-525(a)', 'section 42-525(d)', 'portal.ct.gov/ag/common/complaint-form-landing-page', 'Consumer Data Privacy', 'section 42-518(d)'] },
    { place: 'tennessee', name: 'Tennessee', law: 'tipa', days: 45, absent: others + ['not required to authenticate'],
      words: ['Tennessee Information Protection Act', 'Tenn. Code Ann. 47-18-3301', 'Tenn. Code Ann. 47-18-3304(a)(2)(C)', 'personal information provided by or obtained about me',
              'Tenn. Code Ann. 47-18-3304(a)(2)(E)', 'selling personal information about me, targeted advertising, and profiling', '47-18-3304(b)(1)', 'forty-five (45) days',
              'Tenn. Code Ann. 47-18-3304(b)(3)', 'twice annually', 'Tenn. Code Ann. 47-18-3304(b)(2)', 'how to appeal', 'Tenn. Code Ann. 47-18-3303', '($25,000,000)'],
      office: 'Tennessee Attorney General', advice: ['Tenn. Code Ann. 47-18-3313(a)', 'Tenn. Code Ann. 47-18-3313(e)', 'tn.gov/attorneygeneral/working-for-tennessee/consumer/file-a-complaint.html',
                                                     'Tenn. Code Ann. 47-18-3304(c)'] }
  ].each do |item|
    it "quotes #{item[:name]}'s own privacy law" do
      expect(FDB::Laws::PLACES[item[:place]]).to eq([item[:name], item[:law]])
      expect_catch_all_last
      request = sent_request(item[:place])
      item[:words].each { |words| expect(request['body']).to include(words) }
      expect(request['body'].downcase).not_to match(no_id), 'the letter offers no identity document'
      item[:absent].each { |other| expect(request['body']).not_to include(other), "a #{item[:name]} letter quotes #{item[:name]} law" }
      expect(FDB::Laws::DEADLINE_DAYS[item[:law]]).to eq(item[:days])
      expect(final_notice(request)['body']).to include(item[:office])
      item[:advice].each { |words| expect(FDB::Laws::REGULATOR[item[:law]][1]).to include(words) }
    end
  end

  it 'asks in Turkish under the KVKK for Türkiye, and warns of the sixty-day limit' do
    expect(FDB::Laws::PLACES['turkey']).to eq(%w[Türkiye kvkk])
    expect_catch_all_last
    request = sent_request('turkey')
    turkish, english = request['body'].split('In English: ')
    ['6698 sayılı Kişisel Verilerin Korunması Kanunu', '11 inci maddesinin birinci fıkrasının (e) bendi', '(f) bendi', '7 nci madde', 'en geç otuz gün içinde ücretsiz'].each do |words|
      expect(turkish).to include(words), 'the Communiqué (Article 4(2)) takes applications in Turkish'
    end
    ['Law No. 6698', 'Article 11(1)(e)', 'Article 11(1)(f)', 'Article 13(2)', 'within thirty days at the latest'].each { |words| expect(english).to include(words) }
    expect(request['body'].downcase).not_to match(/attach|enclos|copy of my|identity document|kimlik/), 'the letter offers no identity document'
    expect(request['body']).not_to include('General Data Protection Regulation')
    expect(FDB::Laws::DEADLINE_DAYS['kvkk']).to eq(30)
    expect(final_notice(request)['body']).to include('Kişisel Verileri Koruma Kurulu')
    advice = FDB::Laws::REGULATOR['kvkk'][1]
    ['sikayet.kvkk.gov.tr', 'e-Devlet', 'Without e-Devlet, write by post', 'within sixty days of the day your request reached it', 'Article 14(2)', 'Law No. 3071'].each do |words|
      expect(advice).to include(words)
    end
    expect(FDB::Person.more(state).any? { |tip| tip.include?('Article 5') && tip.include?('KEP') }).to be(true), 'an ordinary email may not count as an application'
  end

  it 'follows the regulators\' own rules in complaint advice' do
    expect(FDB::Laws::REGULATOR['uk_gdpr'][1]).to include('Data protection complaint'), 'since the Data (Use and Access) Act the ICO asks for the complaint made to the company'
    %w[oipc.ab.ca oipc.bc.ca].each do |address|
      expect(FDB::Laws::REGULATOR['pipeda'][1]).to include(address), 'the provincial Acts apply when the information never left Alberta or British Columbia'
    end
  end
end
