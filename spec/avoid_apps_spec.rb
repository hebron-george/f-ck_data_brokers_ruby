# frozen_string_literal: true

# Avoiding new app-* platform letters and forms (such as app-x-twitter) across CLI, menu, MCP, and pipeline.
RSpec.describe 'avoiding app platforms' do
  before do
    person('california')
    state['brokers'].update(
      'app-x-twitter' => { 'name' => 'X (Twitter)', 'email' => '', 'website' => 'https://x.example.com', 'rights_url' => 'https://x.example.com/forms/privacy',
                           'delete_url' => 'https://x.example.com/deactivate', 'export_url' => 'https://x.example.com/archive', 'source' => 'platform, read on its own pages' },
      'app-discord' => { 'name' => 'Discord', 'email' => 'privacy@discord.example.com', 'website' => 'https://discord.example.com',
                         'rights_url' => 'https://discord.example.com/privacy', 'delete_url' => 'https://discord.example.com/delete',
                         'export_url' => 'https://discord.example.com/export', 'source' => 'platform, read on its own pages' },
      'app-spotify' => { 'name' => 'Spotify', 'email' => 'privacy@spotify.example.com', 'website' => 'https://spotify.example.com',
                         'rights_url' => 'https://spotify.example.com/privacy', 'source' => 'platform, read on its own pages' },
      'ca-social-data' => { 'name' => 'Social Data Broker LLC', 'email' => 'privacy@socialdata.example.com', 'website' => 'https://socialdata.example.com',
                            'rights_url' => 'https://socialdata.example.com/privacy', 'source' => 'california registry' },
      'ca-x-data' => { 'name' => 'X Data Form Broker LLC', 'email' => '', 'website' => 'https://xdataform.example.com',
                       'rights_url' => 'https://xdataform.example.com/optout', 'source' => 'california registry' }
    )
  end

  def brokers_of(requests)
    requests.map { |r| r['broker'] }
  end

  it 'blocks new requests while kept on, and lets sent requests carry on' do
    # Default behavior: naming an app-* with --match writes to it.
    expect(brokers_of(FDB::Tracker.prepare(state, 10, 'Discord'))).to eq(['app-discord'])
    expect(brokers_of(FDB::Tracker.prepare_forms(state, 10, 'X (Twitter)'))).to eq(['app-x-twitter'])
    # Sent app request with a queued answer waiting to go.
    sent_app = FDB::Tracker.prepare(state, 10, 'Spotify')[0]
    FDB::Tracker.mark_sent(state, [sent_app['ref']])
    FDB::Replies.read_reply(state, sent_app['ref'], 'Please send a copy of your passport.')
    expect(state['mail'].map { |m| m['label'] }).to eq(['answer-wants_id'])

    # Turning app emails OFF discards only the 2 unsent drafts; the sent request and its queued answer carry on.
    done = FDB::Roster.app_policy(state, true)
    expect(done['avoid_apps']).to be(true)
    expect(done['written_to']).to be(false)
    expect([done['platforms'], done['with_email'], done['removed_drafts']]).to eq([3, 2, 2])
    expect(brokers_of(state['requests'].values)).to eq(['app-spotify'])
    expect(state['mail'].map { |m| m['label'] }).to eq(['answer-wants_id'])
    expect(FDB::Records.unsent(state).map { |i| i['ref'] }).to include(sent_app['ref'])
    expect(Pathname(FDB::Pages.write_send_page(state)).read).to include(sent_app['ref'])

    # Marking all sent records the queued answer for the already-sent app-* request.
    expect(FDB::Tracker.record_sent(state, ['all'])).to eq([sent_app['ref'] + ' (answer-wants_id)'])
    expect(state['mail']).to eq([])

    # Overdue already-sent app-* requests still get chased/reminded while apps are off.
    state['requests'][sent_app['ref']]['due_at'] = 1
    expect(FDB::Tracker.chase(state)['reminders'].map { |item| item['ref'] }).to eq([sent_app['ref']])

    # An already-sent app-* request that moved to a form can still use form_demands_id.
    state['requests'][sent_app['ref']].update('state' => 'form', 'via' => 'form')
    expect(FDB::Tracker.form_demands_id(state, sent_app['ref'])['kind']).to eq('wants_id')

    # Partial and exact --match never write new requests to any app-* entry while non-app brokers still work.
    expect(FDB::Tracker.prepare(state, 10, 'Discord')).to eq([])
    expect(FDB::Tracker.prepare_forms(state, 10, 'X (Twitter)')).to eq([])
    expect(brokers_of(FDB::Tracker.prepare(state, 10, 'Social Data'))).to eq(['ca-social-data'])
    expect(brokers_of(FDB::Tracker.prepare_forms(state, 10, 'X Data Form'))).to eq(['ca-x-data'])

    # Defense-in-depth: stray unsent app-* drafts (sent_at == 0) are excluded from sending/forms/redraft.
    state['requests']['req-stray01'] = { 'ref' => 'req-stray01', 'broker' => 'app-discord', 'law' => 'ccpa', 'state' => 'draft',
                                         'subject' => 'Subj', 'body' => 'Body', 'sent_at' => 0, 'due_at' => 0, 'answers' => [] }
    state['requests']['req-stray02'] = { 'ref' => 'req-stray02', 'broker' => 'app-x-twitter', 'law' => 'ccpa', 'state' => 'form', 'via' => 'form',
                                         'subject' => 'Subj', 'body' => 'Body', 'sent_at' => 0, 'due_at' => 0, 'answers' => [] }
    expect(FDB::Records.unsent(state).map { |i| i['ref'] }).not_to include('req-stray01')
    send_html = Pathname(FDB::Pages.write_send_page(state)).read
    expect(send_html).not_to include('req-stray01')
    expect(send_html).not_to include('Discord')
    expect { FDB::Tracker.form_demands_id(state, 'req-stray02') }.to raise_error(FDB::Errors::Oops)
    social_ref = state['requests'].values.find { |r| r['broker'] == 'ca-social-data' }['ref']
    recorded = FDB::Tracker.record_sent(state, ['all'])
    expect(recorded).to include(social_ref)
    expect(recorded).not_to include('req-stray01')
    expect(state['requests']['req-stray01']['state']).to eq('draft')
    FDB::Tracker.redraft(state)
    expect(state['requests']).not_to include('req-stray01')
    expect(state['requests']).not_to include('req-stray02')
  end

  it 'shows in status, find and apps, and keeps to it when the list is loaded' do
    expect(FDB::Tracker.status(state)['app_platforms']).to include('only when named with --match')
    expect(FDB::Roster.find_brokers(state, 'Discord')['brokers'][0]['status']).to include('written to only when named')

    FDB::Roster.app_policy(state, true)
    expect(FDB::Tracker.status(state)['app_platforms']).to include('excluded; no app-* emails or forms')
    expect(FDB::Roster.find_brokers(state, 'Discord')['brokers'][0]['status']).to include('excluded while app emails are off')
    apps_view = FDB::Roster.apps(state, 'X')
    expect(apps_view.size).to eq(1)
    expect(apps_view[0]['name']).to eq('X (Twitter)')
    expect(apps_view[0]['letter']).to include('app-* emails are off')
    expect(apps_view[0]['their_privacy_page']).to start_with('https://')
    expect(apps_view[0]['download_your_data_first']).to start_with('https://')

    # Shipped platforms.json integration and load_brokers cleanup
    FDB::Registry.apps_list = FDB::Storage::DATA.join('platforms.json')
    stub_const('FuckDataBrokers::Registry::SOURCES', FDB::Registry::SOURCES.map { |source| source.merge('least' => 1, 'url' => '') })
    FDB::Roster.load_brokers(state)
    expect(state['brokers']).to include('app-x-twitter')
    expect(FDB::Tracker.prepare(state, 100, 'Discord')).to eq([])
    expect(FDB::Tracker.prepare_forms(state, 100, 'X (Twitter)')).to eq([])
  end

  it 'takes the apps command, and says why a named app was skipped' do
    FDB::Storage.save(state)
    run = lambda do |*args, code: 0|
      out = output_of { expect(FDB::CLI.main(args)).to eq(code) }
      out
    end
    out = run.call('apps', 'off')
    expect(out).to include('App platforms (app-*): OFF')
    expect(out).to include('Requests already sent carry on.')
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(true)
    expect(run.call('letters', '--match', 'Discord')).to include('Skipped app-* platform (app-* platforms are turned off; run "apps on" to allow named ones): Discord.')
    expect(run.call('forms', '--match', 'X (Twitter)')).to include('Skipped app-* platform (app-* platforms are turned off; run "apps on" to allow named ones): X (Twitter).')
    out = run.call('apps', 'Twitter')
    expect(out).to include('App platforms (app-*): OFF')
    expect(out).to include('X (Twitter)')
    expect(run.call('apps', '--on')).to include('App platforms (app-*): ON')
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(false)
    run.call('apps', '--off')
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(true)
    expect(run.call('apps', '--off', '--on', code: 1)).to include('not both')
    expect(run.call('apps', '--off', 'Twitter', code: 1)).to include('by itself')
  end

  it 'shows the platform pages in the menu before it asks to change anything' do
    FDB::Storage.save(state)
    apps_number = (FDB::Menu::MENU.map(&:first).index('apps') + 1).to_s
    menu_with = lambda do |*answers|
      queue, prompts = answers.dup, []
      allow(FDB::Prompts).to receive(:read_prompt) do |prompt = '', **|
        prompts << prompt
        raise EOFError if queue.empty?

        queue.shift
      end
      [output_of { FDB::Menu.menu }, prompts]
    end

    # Pressing Enter leaves setting unchanged, after showing platform pages first.
    text, prompts = menu_with.call(apps_number, '')
    expect(text).to include('https://x.example.com/forms/privacy')
    expect(text.index('X (Twitter)')).to be < text.index('Right now: app-* platforms')
    expect(prompts.any? { |p| p.include?('Allow writing to app-* platforms') }).to be(true)
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(false)

    # Answering "n" turns app-* emails OFF; answering "y" turns them back ON.
    expect(menu_with.call(apps_number, 'n')[0]).to include('App platforms (app-*): OFF')
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(true)
    text, = menu_with.call(apps_number, 'y')
    expect(text).to include('avoiding all app-* platforms')
    expect(text).to include('App platforms (app-*): ON')
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(false)
  end

  it 'can be turned on and off over MCP' do
    FDB::Storage.save(state)
    call = lambda do |tool, **args|
      result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call',
                                          'params' => { 'name' => tool, 'arguments' => args.transform_keys(&:to_s) } })['result']
      [result['isError'], JSON.parse(result['content'][0]['text'])]
    end
    error, result = call.call('fdb_apps', on: 'no')
    expect(error).to be(false)
    expect(result['avoid_apps']).to be(true)
    expect(result['platforms'].size).to eq(3)
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(true)
    error, result = call.call('fdb_status')
    expect(error).to be(false)
    expect(result['app_platforms']).to include('excluded; no app-* emails or forms')
    expect(call.call('fdb_write_letters', match: 'Discord')).to match([false, include('written' => 0)])
    expect(call.call('fdb_forms', match: 'X (Twitter)')).to match([false, include('forms' => [])])
    error, result = call.call('fdb_apps', on: 'yes')
    expect(error).to be(false)
    expect(result['avoid_apps']).to be(false)
    expect(FDB::Roster.apps_avoided(FDB::Storage.load)).to be(false)
    expect(call.call('fdb_write_letters', match: 'Discord')).to match([false, include('written' => 1)])
  end
end
