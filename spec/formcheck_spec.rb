# frozen_string_literal: true

# Reading a broker's web form before you fill it in, from local pages only.
RSpec.describe 'reading a form' do
  visible_when = lambda do |choice|
    { 'rules' => [{ 'ruleConditions' => [{ 'selectedField' => 'requestTypes', 'ruleSubConditions' => [{ 'comparisonOperator' => 'EQUALS', 'valueToCompareWith' => choice }] }],
                    'actions' => [{ 'action' => 'SHOW_QUESTION' }] }] }
  end
  onetrust_form = '<html><script id="dsar-components-state" type="application/json">' + JSON.generate({
    'G.json./assets/configs/environment.json?' => { 'body' => { 'production' => true } },
    'G.json.http://datasubject-access:8080/datasubject/v2/webform/abc/publish?' => { 'body' => {
      'requestTypes' => [{ 'fieldName' => 'RequestType1', 'isSelected' => true }, { 'fieldName' => 'RequestType2', 'isSelected' => true }],
      'formTranslations' => { 'en-us' => { 'RequestType1' => 'Delete my information', 'RequestType2' => 'Access my information', 'firstName' => 'First Name', 'email' => 'Email',
                                           'phoneNumber' => 'Phone Number', 'address' => 'Street Address', 'dateOfBirth' => 'Date of Birth',
                                           'nationalId' => 'Social Security Number (last 4)', 'country' => 'Country', 'loyaltyId' => 'Loyalty ID',
                                           'formField9' => 'Is there a minor in the household?', 'zip' => 'Zip' } },
      'formFields' => [
        { 'fieldKey' => 'requestTypes', 'inputType' => 'Multiselect', 'isSelected' => true, 'isRequired' => true },
        { 'fieldKey' => 'firstName', 'inputType' => 'Text Field', 'isSelected' => true, 'isRequired' => true },
        { 'fieldKey' => 'email', 'inputType' => 'Email', 'isSelected' => true, 'isRequired' => true },
        { 'fieldKey' => 'phoneNumber', 'inputType' => 'Phone', 'isSelected' => true, 'isRequired' => true },
        { 'fieldKey' => 'address', 'inputType' => 'Text Field', 'isSelected' => true, 'isRequired' => false },
        { 'fieldKey' => 'country', 'inputType' => 'Select', 'isSelected' => true, 'isRequired' => true },
        { 'fieldKey' => 'zip', 'inputType' => 'Text Field', 'isSelected' => false, 'isRequired' => true },
        { 'fieldKey' => 'loyaltyId', 'inputType' => 'Text Field', 'isSelected' => true, 'isHidden' => true, 'isRequired' => true },
        { 'fieldKey' => 'moreDetailsHelpText', 'inputType' => 'TextBlock', 'isSelected' => true },
        # shown only for an access request: never on a deletion
        { 'fieldKey' => 'dateOfBirth', 'inputType' => 'DateTime', 'isSelected' => true, 'isRequired' => true, 'hasVisibilityRule' => true, 'visibilityRules' => visible_when.call('RequestType2') },
        # shown for a deletion: asked
        { 'fieldKey' => 'nationalId', 'inputType' => 'Text Field', 'isSelected' => true, 'isRequired' => true, 'hasVisibilityRule' => true, 'visibilityRules' => visible_when.call('RequestType1') },
        # a rule on some other answer: only sometimes
        { 'fieldKey' => 'formField9', 'inputType' => 'Text Field', 'isSelected' => true, 'isRequired' => true, 'hasVisibilityRule' => true }
      ],
      'formSettingInputs' => [{ 'fieldName' => 'AttachmentSubmission', 'value' => true }],
      'idVerification' => { 'EmailVerification' => true, 'EnablePhoneNumberVerification' => true, 'IdVerificationEnabled' => false }
    } }
  }).gsub('"', '&q;') + '</script></html>'

  google_form = '<script>var FB_PUBLIC_LOAD_DATA_ = ' + JSON.generate([nil, ['about', [
    [1, 'Where do you live?', nil, 2, [[11, [['US'], ['Outside the US']], 1]]],
    [2, 'Email Address', nil, 0, [[12, nil, 1]]],
    [3, 'US residents', nil, 8, nil],
    [4, 'Street Address', nil, 0, [[14, nil, 1]]],
    [5, 'Telephone', nil, 0, [[15, nil, 0]]]
  ]]]) + ';</script>'

  plain_form = <<~HTML.chomp
    <form action="/x" method="post"><input type="hidden" name="token" value="1">
    <label for="n">Full name <span class="gfield_required">*</span></label><input id="n" name="name">
    <label for="e">Email</label><input id="e" name="email" required>
    <label for="b">Birthdate</label><input id="b" name="dob" aria-required="true">
    <label>Phone <input name="phone"></label>
    <label for="p">Proof of authorization (agents) *</label><input id="p" type="file" name="proof">
    <input type="submit" value="Send"></form>
  HTML

  # A label that sits before its box, field names hidden in base64, a hidden list of required fields,
  # decoy boxes for robots, and the site's own search form above it all.
  formmail_form = <<~HTML.chomp
    <nav><label class="toggle"><a href="/lists">Mailing Lists</a></label></nav><form action="search.php"><input type="text" name="search"></form>
    <form method="post" action="backend/send.php">
    <div><input class="form_field_main" type="text" name="ERA"><input class="form_field_main" type="text" name="FIP"></div>
    <label>First Name: <req>*</req></label><input type="text" name="Rmlyc3ROYW1l">
    <label>Birth Year: <req>*</req></label><input type="text" name="QmlydGhZZWFy">
    <label>Address: <req>*</req></label><input type="text" name="QWRkcmVzczE=">
    <label>Zip Code: </label><input type="text" name="Wmlw">
    <label>Email Address:</label><input type="text" name="RW1haWw=">
    <label>Phone Number:</label><input type="text" name="UGhvbmVOdW1iZXI=">
    <input type="hidden" name="required" value="FirstName,Address1,Zip,Email"></form>
  HTML

  let(:privacy) { 'https://broker1.example.com/privacy' }

  def form_broker
    person
    state['brokers'].values.first # Example Broker 1: broker1.example.com
  end

  def check(url, page, broker = form_broker)
    FDB::FormCheck.check_form(url, broker, ->(_url, _broker) { page })
  end

  # A stand-in for the web: answers every request with `body`, and records what was asked.
  def web_answering(body)
    asked = []
    allow(FDB::FormCheck).to receive(:public_get) do |url, headers|
      asked << [url, headers]
      response = Net::HTTPOK.new('1.1', '200', 'OK')
      [response, body.b]
    end
    asked
  end

  it 'says what a deletion request on a OneTrust form must give, and what it need not' do
    found = check('https://privacyportal.onetrust.com/webform/a/b', onetrust_form)
    expect(found['made_with']).to eq('OneTrust')
    labels = found['fields'].map { |f| f['label'] }
    expect(labels).not_to include('Date of Birth'), 'shown only for access requests'
    expect(labels).not_to include('Zip'), 'not on the form'
    expect(labels).not_to include('Loyalty ID'), 'hidden'
    expect(found['needs']).to eq(['identity document', 'phone number'])
    expect(found['optional']).to eq(['file upload', 'street address'])
    expect(found['email_check'] && found['phone_check']).to be(true)
    expect(found['meaning']).to include('It insists on: identity document, phone number.')
    expect(found['meaning']).to include('run "noid"')
    expect(found['fields'].find { |f| f['label'].start_with?('Is there a minor') }['required']).to eq('sometimes')
  end

  it 'counts the later sections of a Google Form as sometimes' do
    found = check('https://docs.google.com/forms/d/e/x/viewform', google_form)
    expect(found['made_with']).to eq('Google Forms')
    expect([found['needs'], found['may_need'], found['optional']]).to eq([[], ['street address'], ['phone number']])
    expect(found['meaning']).to include('It needs nothing your letter did not already give them.')
    [['State', 'region'], ['In which state do you reside?', 'region'], ['Please state what information you would like deleted', ''],
     ['Please state the Personal Information you would like corrected', '']].each do |label, asks|
      expect(FDB::FormCheck.asks_for(label)).to eq(asks), label
    end
  end

  it 'reads labels and required marks on a plain form, and does not ask you for an agent\'s upload' do
    found = check(privacy, plain_form)
    expect(found['fields'].to_h { |f| [f['label'], f['required']] })
      .to eq({ 'Full name' => 'yes', 'Email' => 'yes', 'Birthdate' => 'yes', 'Phone' => 'no', 'Proof of authorization (agents)' => 'sometimes' })
    expect([found['needs'], found['may_need'], found['optional']]).to eq([['date of birth'], ['file upload'], ['phone number']])
  end

  it 'reads a label before its box, and a hidden list of required fields' do
    found = check(privacy, formmail_form)
    expect(found['fields'].to_h { |f| [f['label'], f['required']] })
      .to eq({ 'First Name:' => 'yes', 'Birth Year:' => 'yes', 'Address:' => 'yes', 'Zip Code:' => 'yes', 'Email Address:' => 'yes', 'Phone Number:' => 'no' })
    expect([found['needs'], found['optional']]).to eq([['date of birth', 'postal code', 'street address'], ['phone number']])
    # A box with no label that must be filled is a question, not a trap; a research company's form is not a site search.
    ['<form method="post"><label for="e">Email *</label><input id="e" name="email" required><p>Date of birth</p><input name="dob" required></form>',
     '<form action="/research/opt-out" method="post"><label for="e">Email *</label><input id="e" name="email" required>' \
     '<label for="d">Date of birth *</label><input id="d" name="dob" required></form>'].each do |page|
      expect(check(privacy, page)['needs']).to eq(['date of birth']), page
    end
  end

  it 'takes a box whose class says required as required' do
    # Canada Pages' removal form: jQuery Validate marks every box with class="required", and checks it in the browser.
    page = '<form action="https://example.com/directory/search.php" class="custom_search"><input placeholder="What do you want to find?" name="txtwhat"></form>' \
           '<form action="/remove-info-submit.php" method="post" onSubmit="return validate_form_info(this)">' \
           '<label> Full Name: <input name="name" class="form-control required" type="text"></label>' \
           '<label> Address: <input name="address" class="form-control required" type="text"></label>' \
           '<label> Phone: <input name="phone" class="form-control required number" type="text"></label>' \
           '<label> Fax: <input name="fax" class="form-control not-required" type="text"></label>' \
           '<label> Email Address: <input name="email" class="form-control required email" type="text"></label></form>'
    found = check(privacy, page)
    expect(found['fields'].to_h { |f| [f['label'], f['required']] })
      .to eq({ 'Full Name:' => 'yes', 'Address:' => 'yes', 'Phone:' => 'yes', 'Fax:' => 'no', 'Email Address:' => 'yes' })
    expect(found['needs']).to eq(['phone number', 'street address'])
  end

  it 'calls a page built by scripts unknown, and never guesses' do
    found = check(privacy, '<div id="root"></div><script src="app.js"></script>')
    expect([found['made_with'], found['fields']]).to eq(['unknown', []])
    expect(found['meaning']).to include('Open it and look')
    ['<form action="/search"><input name="q" aria-label="Search"></form>',
     '<form><label for="s">What can we help you find?</label><input id="s" name="s"><select name="where"></select></form>'].each do |search|
      expect(check(privacy, search)['made_with']).to eq('unknown'), search
    end
  end

  it 'reads only their own site or a form service' do
    broker = form_broker
    [[privacy, true], ['https://www.broker1.example.com/x', true], ['https://privacyportal.onetrust.com/webform/a/b', true],
     ['https://acme-privacy.my.onetrust.com/webform/a/b', true], ['https://docs.google.com/forms/d/e/x/viewform', false], ['https://docs.google.com/document/d/x', false],
     ['http://broker1.example.com/privacy', false], ['https://tracker.example.net/click?u=1', false], ['https://evil-onetrust.com/x', false]].each do |url, ok|
      expect(FDB::FormCheck.form_host_allowed(url, broker)).to eq(ok), url
    end
    asked = web_answering('<form></form>')
    expect { FDB::FormCheck.read_page('https://tracker.example.net/click', broker) }.to raise_error(FDB::Errors::Oops)
    expect(asked).to eq([])
    FDB::FormCheck.read_page(privacy, broker)
    headers = asked[0][1]
    expect(headers.keys.map(&:downcase)).not_to include('cookie')
    expect(headers['User-Agent']).to include('fuck_data_brokers')
  end

  it 'checks every hop of a redirect before asking for it' do
    broker = form_broker
    expect(FDB::FormCheck.redirect_hop(privacy, 'https://privacyportal.onetrust.com/webform/a/b', broker)).to eq('https://privacyportal.onetrust.com/webform/a/b')
    ['http://broker1.example.com/privacy', 'https://tracker.example.net/x', 'ftp://broker1.example.com/f'].each do |elsewhere|
      expect { FDB::FormCheck.redirect_hop(privacy, elsewhere, broker) }.to raise_error(FDB::Errors::Oops), elsewhere
    end
    # And read_page asks for none of a redirect's hops that would leave: the refusal comes before the request.
    asked = []
    allow(FDB::FormCheck).to receive(:public_get) do |url, _headers|
      asked << url
      moved = Net::HTTPFound.new('1.1', '302', 'Found')
      moved['Location'] = 'https://tracker.example.net/x'
      [moved, ''.b]
    end
    expect { FDB::FormCheck.read_page(privacy, broker) }.to raise_error(FDB::Errors::Oops, /tracker\.example\.net/)
    expect(asked).to eq([privacy])
  end

  # Anyone can make a Google Form, so a link to one proves nothing about whose it is. It counts as the broker's only
  # when it is the very form their record names, or their own site redirects to it. A reply that names another is still
  # read and the request still goes to their form: their own page, with the link set aside and named, so the person can
  # look at it themselves.
  it 'counts a Google Form as theirs only when their record names it or their own site sends you there' do
    theirs = 'https://docs.google.com/forms/d/e/1FAIpQLSeTheirOwnForm0123456789/viewform'
    stranger = 'https://docs.google.com/forms/d/e/1FAIpQLSeSomeoneElses0123456789/viewform'
    broker = form_broker
    broker['rights_url'] = broker['website'] = theirs # as one registry has it: no site but the form
    [[theirs, true], [theirs.sub('/viewform', '/viewform?usp=sf_link'), true], [stranger, false], ['https://docs.google.com/document/d/x', false],
     ['https://www.google.com/', false], ['https://docs.google.com/forms/u/0/', false]].each do |url, ok|
      expect(FDB::FormCheck.form_host_allowed(url, broker)).to eq(ok), url
    end
    broker['rights_url'], broker['website'] = '', 'https://broker1.example.com'
    expect(FDB::FormCheck.redirect_hop(privacy, stranger, broker)).to eq(stranger), 'their own site sending you there vouches for it'
    ['https://privacyportal.onetrust.com/webform/a/b', theirs].each do |start|
      expect { FDB::FormCheck.redirect_hop(start, stranger, broker) }.to raise_error(FDB::Errors::Oops), start
    end

    request = sent_request
    broker = state['brokers'][request['broker']]
    result = FDB::Replies.read_reply(state, request['ref'], 'This mailbox is not monitored. Please fill in our deletion form: ' + stranger)
    expect([result['kind'], request['state']]).to eq(%w[use_form form]), 'the reply is still read and the request still goes to their form'
    expect(request).not_to include('form_url')
    expect(FDB::FormCheck.request_form(state, request)).to eq(FDB::Addresses.form_url(broker)), "their own page, not the stranger's form"
    expect(result['meaning']).to include(stranger), 'the link set aside is named'
    asked = web_answering(google_form)
    found = FDB::FormCheck.form_check(state, request['ref'], stranger)
    expect(asked.last[0]).to eq(stranger), 'a form the person gives themselves is read for them'
    expect(found['meaning']).to include('anyone can make one')
    expect(request).not_to include('form_url'), 'and reading it does not make it theirs'
    broker['rights_url'] = theirs
    FDB::Replies.read_reply(state, request['ref'], 'Please fill in our deletion form: ' + theirs)
    expect(request['form_url']).to eq(theirs), 'the form their record names is kept'
  end

  it 'lets a label around its box name that box, and calls an odd page unknown, not a crash' do
    broker = form_broker
    page = '<form><label>Date of birth <input name="f3" required></label><label>Your name <input name="f1" required></label></form>'
    expect(FDB::FormCheck.html_form_fields(page)['fields'].map { |f| [f['label'], f['required']] }).to eq([['Date of birth', 'yes'], ['Your name', 'yes']])
    script = '<script id="dsar-components-state" type="application/json">'
    [script + '{"a/webform/b": {"body": {"requestTypes": [{"isSelected": true}]}}}</script>', script + '{"a/webform/b": {"body": {"formTranslations": null}}}</script>',
     script + '{nope</script>', '<script>var FB_PUBLIC_LOAD_DATA_ = [null];</script>'].each do |odd|
      expect(check(privacy, odd, broker)['made_with']).to eq('unknown'), odd
    end
    [['Year of birth', 'date of birth'], ['Postal address', 'street address'], ['Postal code', 'postal code']].each do |label, asks|
      expect(FDB::FormCheck.asks_for(label)).to eq(asks), label
    end
  end

  it 'never turns the settled answer into a form for a broker with no form page' do
    request = sent_request
    broker = state['brokers'][request['broker']]
    broker.delete('website')
    broker.delete('rights_url')
    result = FDB::Replies.read_reply(state, request['ref'], 'Please submit your deletion request through our privacy portal: https://privacyportal.onetrust.com/webform/t/delete')
    expect([result['kind'], request['state'], result['answer']['kind']]).to eq(%w[use_form answered use_form])
  end

  it 'never keeps a link that carries your per-broker address' do
    request = sent_request
    broker = state['brokers'][request['broker']]
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california', '', false, 'optout.example.net')
    alias_address = FDB::Person.for_broker(state['profile'], broker)['email']
    FDB::Replies.read_reply(state, request['ref'], 'Please submit your deletion request through our privacy portal: https://broker1.example.com/request?email=' + FDB::Pages.quote(alias_address))
    expect(request['state']).to eq('form')
    expect(request.fetch('form_url', '')).not_to include('request?email='), 'opening it would tell them their mail was read'
  end

  it 'keeps the form a reply names, but never a link made for you' do
    broker = form_broker
    profile = state['profile']
    reply = "To opt out of sales click here https://privacyportal.onetrust.com/webform/t/optout.\n" \
            "For a data deletion request, please click here <https://privacyportal.onetrust.com/webform/t/delete>.\n" \
            'Track: https://abc.r.us-east-1.awstrack.me/I0/x and yours: https://broker1.example.com/r?e=avery%40example.com'
    expect(FDB::FormCheck.form_link(reply, broker, profile)).to eq('https://privacyportal.onetrust.com/webform/t/delete')
    expect(FDB::FormCheck.form_link('Confirm: https://broker1.example.com/confirm/avery@example.com', broker, profile)).to eq('')
    expect(FDB::FormCheck.form_link('See https://broker1.example.com/req-1a2b3c4d/form', broker, profile, 'req-1a2b3c4d')).to eq('')
  end

  it 'keeps the link of a "use our form" reply, and checkform reads it' do
    request = sent_request
    portal = 'https://privacyportal.onetrust.com/webform/t/delete'
    result = FDB::Replies.read_reply(state, request['ref'], 'This mailbox is not monitored. Please submit your deletion request through our privacy portal: ' + portal)
    expect(result['form']).to eq(portal)
    expect(FDB::FormCheck.request_form(state, request)).to eq(portal)
    read = []
    allow(FDB::FormCheck).to receive(:read_page) do |url, *|
      read << url
      onetrust_form
    end
    found = FDB::FormCheck.form_check(state, request['ref'])
    expect(read[0]).to eq(portal)
    expect(found['needs']).to eq(['identity document', 'phone number'])
    expect(request['form_check']['needs']).to eq(['identity document', 'phone number'])
    page = Pathname(FDB::Pages.write_forms_page(state)).read
    expect(page).to include('href="' + portal + '"')
    expect(page).to include('What it asks:')
    expect { FDB::FormCheck.form_check(state, 'req-00000000') }.to raise_error(FDB::Errors::Oops)
    [Errno::ETIMEDOUT.new('timed out'), Net::ReadTimeout.new, EOFError.new('end of file reached')].each do |problem|
      allow(FDB::FormCheck).to receive(:read_page).and_raise(problem)
      expect { FDB::FormCheck.form_check(state, request['ref']) }.to raise_error(FDB::Errors::Oops, /could not be read/), problem.class.name
    end
    lower = FDB::FormCheck.html_form_fields('<form><label for="d">Date of birth (required)</label><input id="d" name="dob"></form>')
    expect(lower['fields'][0]['label']).to eq('Date of birth')
    expect(lower['fields'][0]['required']).to eq('yes')
  end
end
