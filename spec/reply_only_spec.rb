# frozen_string_literal: true

# A mailbox made only for privacy requests: brokers reply to it, but it is never a detail to find someone by.
RSpec.describe 'a reply-only mailbox' do
  new_address, known = 'avery.requests@example.org', 'avery@example.com'

  define_method(:setup_reply_only) do |**where|
    details = { city: 'Sampleville', region: 'CA', country: 'USA', place: 'california' }.merge(where)
    FDB::Person.set_profile(state, 'Avery Exampleton', new_address, details[:city], details[:region], details[:country], details[:place], known, true)
    FDB::Roster.import_registry(state, FdbSupport::REGISTRY)
  end

  def details_block(body)
    body.split("locate my records:\n", 2)[1].split("\n\n", 2)[0]
  end

  def call(tool, **args)
    JSON.parse(FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call', 'params' => { 'name' => tool, 'arguments' => args.transform_keys(&:to_s) } })['result']['content'][0]['text'])
  end

  it 'gives in letters only the address brokers know, and says what the new one is' do
    setup_reply_only
    letter = FDB::Tracker.prepare(state, 1)[0]
    block = details_block(letter['body'])
    expect(block).to include('Email address: ' + known)
    expect(block).not_to include(new_address), 'no broker can hold an address made for this, so it is not a detail to find anyone by'
    expect(block).not_to include('Other email address')
    expect(letter['body']).to include('I am writing from ' + new_address + ', an address I use only for privacy requests')
    expect(letter['body']).to include('please do not add it to them or link it to me')
    expect(File.read(letter['draft'], encoding: 'UTF-8').split("\n\n", 2)[0]).to include(new_address), 'it is still sent from the new mailbox, so replies come back there'
  end

  it 'lists both addresses as before without it' do
    FDB::Person.set_profile(state, 'Avery Exampleton', new_address, 'Sampleville', 'CA', 'USA', 'california', known)
    FDB::Roster.import_registry(state, FdbSupport::REGISTRY)
    body = FDB::Tracker.prepare(state, 1)[0]['body']
    expect(details_block(body)).to include('Email address: ' + new_address)
    expect(details_block(body)).to include('Other email address: ' + known)
    expect(body).not_to include('only for privacy requests')
    expect(state['profile']).not_to have_key('reply_only')
  end

  it 'needs the address brokers know' do
    expect { FDB::Person.set_profile(state, 'Avery Exampleton', new_address, '', '', '', 'california', '', true) }.to raise_error(FDB::Errors::Oops)
    ['n', 'yes', 1].each do |not_yes| # only a real true turns it on
      FDB::Person.set_profile(state, 'Avery Exampleton', new_address, '', '', '', 'california', known, not_yes)
      expect(state['profile']).not_to have_key('reply_only'), not_yes.inspect
    end
  end

  it 'offers in forms only the address brokers know' do
    setup_reply_only
    state['brokers']['form-only'] = { 'name' => 'Form Only Broker Inc', 'email' => '', 'website' => 'https://formonly.example.com', 'rights_url' => 'https://formonly.example.com/privacy' }
    FDB::Tracker.prepare_forms(state, 10, 'form only')
    page = File.read(FDB::Pages.write_forms_page(state), encoding: 'UTF-8')
    expect(page).to include('data-copy="' + known + '">Copy email')
    expect(page).not_to include(new_address)
    FDB::Storage.save(state)
    enter = call('fdb_forms', match: 'form only')['forms'][0]['enter']
    expect(enter['email']).to eq(known)
    expect(enter).not_to have_key('email2')
    expect(JSON.generate(enter)).not_to include(new_address)
  end

  it 'never gives the new mailbox with a catch-all domain too, and each address stands alone' do
    other = 'avery.old@example.net'
    FDB::Person.set_profile(state, 'Avery Exampleton', new_address, 'Sampleville', 'CA', 'USA', 'california', known + ', ' + other, true, 'optout.example.net')
    FDB::Roster.import_registry(state, FdbSupport::REGISTRY)
    letter = FDB::Tracker.prepare(state, 1)[0]
    alias_address = FDB::Person.for_broker(state['profile'], state['brokers'][letter['broker']])['email']
    expect(letter['body']).not_to include(new_address), 'the mailbox made for these requests is never handed to a broker'
    expect(details_block(letter['body']).count('@')).to eq(2)
    expect(letter['body']).to include('Email address: ' + known)
    expect(letter['body']).to include('Other email address: ' + other)
    expect(letter['body']).to include('I am writing from ' + alias_address)
    send = File.read(FDB::Pages.write_send_page(state), encoding: 'UTF-8')
    expect(send).to include('<b>From:</b> ' + alias_address), 'a mail link cannot choose the From address, so the card names it'
    state['brokers']['form-only'] = { 'name' => 'Form Only Broker Inc', 'email' => '', 'website' => 'https://formonly.example.com', 'rights_url' => 'https://formonly.example.com/privacy' }
    FDB::Tracker.prepare_forms(state, 10, 'form only')
    page = File.read(FDB::Pages.write_forms_page(state), encoding: 'UTF-8')
    expect(page).to include('data-copy="' + known + '">Copy email')
    expect(page).to include('data-copy="' + other + '">Copy other email')
    expect(page).not_to include('optout.example.net'), 'no broker can find you by a per-broker address'
    expect(page).not_to include(new_address)
    FDB::Storage.save(state)
    enter = call('fdb_forms', match: 'form only')['forms'][0]['enter']
    expect([enter['email'], enter['email2']]).to eq([known, other]), 'one address per value'
  end

  it 'rewrites only letters not sent yet when switched on' do
    FDB::Person.set_profile(state, 'Avery Exampleton', new_address, 'Sampleville', 'CA', 'USA', 'california', known)
    FDB::Roster.import_registry(state, FdbSupport::REGISTRY)
    sent, waiting = FDB::Tracker.prepare(state, 2)
    FDB::Tracker.mark_sent(state, [sent['ref']])
    old_sent_body = sent['body']
    FDB::Storage.save(state)
    out = call('fdb_setup', name: 'Avery Exampleton', email: new_address, email2: known, city: 'Sampleville', region: 'CA', country: 'USA', place: 'california', reply_only: 'yes')
    expect(out['reply_only']).to be(true)
    expect(out['rewritten']).to eq([waiting['ref']])
    loaded = FDB::Storage.load
    expect(details_block(loaded['requests'][waiting['ref']]['body'])).not_to include(new_address)
    expect(loaded['requests'][sent['ref']]['body']).to eq(old_sent_body), 'what went out stays as it went out'
  end

  it 'keeps a "no" kept with Enter when setup asks again' do
    # The name is missing, so setup asks again; Enter keeps every earlier answer, the "n" included.
    typing('', new_address, known, 'n', '', '', '', '', '1', 'Avery Exampleton', '', '', '', '', '', '', '', '')
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(state['profile']['name']).to eq('Avery Exampleton')
    expect(state['profile']).not_to have_key('reply_only')
    expect(shown).to include('both email addresses')
    # And a "y" kept the same way stays yes; setup run again later shows it as the default.
    state['profile'] = nil
    typing('', new_address, known, 'y', '', '', '', '', '1', 'Avery Exampleton', '', '', '', '', '', '', '', '')
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(state['profile']['reply_only']).to be(true)
    expect(shown).to include('Letters give brokers only ' + known)
    asked = []
    typing([''] * 9, prompts: asked)
    output_of { FDB::Commands.do_setup(state) }
    expect(asked.any? { |prompt| prompt.include?('(y/n) [y]') }).to be(true)
    expect(state['profile']['reply_only']).to be(true)
  end

  it 'is asked about only with a second address, and wants y or n' do
    asked = []
    typing('Avery Exampleton', new_address, '', '', '', '', '', '1', prompts: asked)
    output_of { FDB::Commands.do_setup(state) }
    expect(asked.any? { |prompt| prompt.include?('(y/n)') }).to be(false)
    expect(state['profile']).not_to have_key('reply_only')
    typing('', '', known, 'maybe', 'yes', '', '', '', '', '')
    shown = output_of { FDB::Commands.do_setup(state) }
    expect(shown).to include('Answer y or n.')
    expect(state['profile']['reply_only']).to be(true)
    # /back from the field after it skips over it when there is no second address.
    typing('', '', '-', '/back', '/back', '', '', '', '', '', '', '')
    output_of { FDB::Commands.do_setup(state) }
    expect(state['profile']).not_to have_key('reply_only')
    expect(state['profile']).not_to have_key('email2')
  end
end
