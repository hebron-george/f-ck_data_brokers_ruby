# frozen_string_literal: true

# Sending: the send page, drafts, and SMTP through a stand-in server.
RSpec.describe 'sending' do
  registry = FdbSupport::REGISTRY

  # Typing at the prompts, with every prompt for a password recorded and answered with a made-up one.
  def answering(typed, asked)
    queue = typed.dup
    allow(FDB::Prompts).to receive(:input) do |prompt = ''|
      asked << prompt
      raise EOFError if queue.empty?

      queue.shift
    end
    allow(FDB::Prompts).to receive(:getpass) do |prompt = ''|
      asked << prompt
      'app-password-for-test'
    end
    allow(FDB::Prompts).to receive(:interactive?).and_return(false)
  end

  it 'never offers on a page a letter that went out' do
    person('california')
    letters = FDB::Tracker.prepare(state, 3)
    state['brokers']['form-a'] = { 'name' => 'Alpha Forms Inc', 'email' => '', 'website' => 'https://form-a.example.com' }
    sheet = FDB::Tracker.prepare_forms(state, 1)[0]
    send_page, forms_page = Pathname(FDB::Pages.write_send_page(state)), Pathname(FDB::Pages.write_forms_page(state))
    expect(send_page.read).to include(letters[0]['ref'])
    # Sent by the tool, or by hand and marked: the pages already written follow without being asked.
    FDB::Tracker.mark_sent(state, [letters[0]['ref'], sheet['ref']])
    FDB::Storage.save(state)
    expect(send_page.read).not_to include(letters[0]['ref']), 'a letter that went out is not offered again'
    expect(send_page.read).to include(letters[1]['ref'])
    expect(forms_page.read).not_to include(sheet['ref'])
    # A person who never opened a page does not get one.
    send_page.delete
    FDB::Storage.save(state)
    expect(send_page).not_to exist
  end

  # Issue #96: the menu said to run "sent all", a command it cannot take, so letters sent with the page's buttons stayed
  # drafts: nothing chased them and a broker's reply to one was refused. Its send step asks first, no password.
  it 'records from the menu the letters sent with the send page' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@gmail.com', '', '', '', 'california')
    FDB::Roster.import_registry(state, registry)
    letters = FDB::Tracker.prepare(state, 5).map { |r| r['ref'] }
    FDB::Storage.save(state)
    expect(Pathname(FDB::Pages.write_send_page(state)).read).to include(FDB::Pages::MENU_SEND), 'the page says how, for the menu too'
    seen = mail_server
    menu_with = lambda do |*typed|
      queue, passwords = ['4'] + typed, []
      used_up = Class.new(StandardError) # not StopIteration: Ruby's loop would take that as the end of the menu
      allow(FDB::Prompts).to receive(:read_prompt) do |prompt, secret: false|
        next (passwords << prompt) && 'app-password-for-test' if secret
        raise used_up if queue.empty?

        queue.shift
      end
      # the menu asks for its next choice: everything typed was used
      output_of { expect { FDB::Menu.menu }.to raise_error(used_up) }
      requests = FDB::Storage.load['requests']
      [letters.select { |ref| requests[ref]['state'] == 'sent' }, passwords]
    end
    expect(menu_with.call('y', letters[0] + ' ' + letters[1])).to eq([letters[0, 2], []]), 'the ones named, and no password'
    expect(menu_with.call('y', '')).to eq([letters, []]), 'Enter: every letter on the send page'
    expect(seen['messages']).to eq([]), 'nothing was sent by the tool'
    saved = FDB::Storage.load # the menu saved its own copy
    letters += FDB::Tracker.prepare(saved, 2).map { |r| r['ref'] }
    FDB::Storage.save(saved)
    sent, passwords = menu_with.call('n')
    expect([sent, passwords.size, seen['messages'].size]).to eq([letters, 1, 2]), '"no": the tool sends them, as before'
  end

  it 'needs no password for the send page, and escapes what brokers put in their names' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'uk')
    FDB::Roster.add_broker(state, 'Bad <script>alert(1)</script> Broker', 'privacy@broker.example.com')
    FDB::Tracker.prepare(state)
    page = Pathname(FDB::Pages.write_send_page(state)).read
    expect(page).not_to include('<script>alert(1)')
    expect(page).to include('href="mailto:privacy%40broker.example.com?subject=')
    expect(page).to include('https://mail.google.com/mail/?view=cm')
    expect(page).to include('Copy letter')
    expect(page).to include('background:#fff;color:#000'), 'readable in a dark-themed browser too'
  end

  it 'recognises free mailboxes, and explains sending without a known server' do
    expect(FDB::Outbound.smtp_host({ 'email' => 'someone@gmail.com' })).to eq('smtp.gmail.com')
    expect(FDB::Outbound.smtp_host({ 'email' => 'someone@unknown.example.org' })).to eq('')
    person
    FDB::Tracker.prepare(state, 1)
    expect { FDB::Tracker.send_all(state) }.to raise_error(FDB::Errors::Oops) do |caught|
      expect(caught.message).to include('example.com'), 'says which address it has no server for (issue #44)'
      expect(caught.message).to include('FDB_SMTP_HOST')
      expect(caught.message).not_to include('paste it when asked'), 'never tells someone who just ran "send" to run "send"'
    end
  end

  # Issue #44: "send" printed its help and stopped for any address outside the few providers it knows.
  it 'asks for the server of a provider it does not know' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.org', '', '', '', 'other')
    FDB::Roster.import_registry(state, registry)
    [['mail.example.org', ['mail.example.org', 587]], ['', nil]].each do |typed, host|
      FDB::Tracker.prepare(state, 1)
      seen = mail_server
      asked = []
      answering([typed], asked)
      shown = output_of { FDB::Commands.attempt { FDB::Commands.do_send(state) } }
      ENV.delete('FDB_SMTP_HOST') # what was typed holds for this run only
      expect(seen['host']).to eq(host)
      expect(asked[0]).to include('example.org'), 'the server is asked for first, naming the address it is for'
      if typed.empty?
        expect(asked.size).to eq(1), 'no server, so no password is asked for'
        expect(shown).to include('send page')
      else
        expect(asked.size).to eq(2), 'then the app password'
        expect(seen['login']).to eq(['avery@example.org', 'app-password-for-test'])
        expect(seen['messages'].size).to eq(1)
      end
    end
  end

  # Issue 52: Outlook.com, Hotmail and Live take only Microsoft's own sign-in, so every app password was refused and the
  # tool blamed the password. It says so before asking for one, and points to the send page.
  it 'never asks an Outlook mailbox for a password it will refuse' do
    # or any address whose server is typed in as Microsoft's
    [['avery@hotmail.com', nil], ['avery@example.org', 'smtp-mail.outlook.com']].each do |address, typed|
      FDB::Person.set_profile(state, 'Avery Exampleton', address, '', '', '', 'other')
      FDB::Roster.import_registry(state, registry)
      FDB::Tracker.prepare(state, 1)
      seen = mail_server
      asked = []
      answering([typed].compact, asked)
      shown = output_of do
        FDB::Commands.attempt { FDB::Commands.do_send(state) }
        FDB::Commands.attempt { FDB::Commands.do_inbox(state) }
      end
      ENV.delete('FDB_SMTP_HOST')
      ENV.delete('FDB_IMAP_HOST')
      expect(asked.size).to eq(typed ? 1 : 0), 'a server it does not know is asked for, a password never is'
      expect(seen['host']).to be_nil, 'nothing connects'
      expect(shown.scan("Microsoft's own sign-in").size).to eq(2), 'sending and reading both say why'
      expect(shown).to include('send page')
    end
    seen = mail_server
    ENV['FDB_SMTP_HOST'] = 'smtp-mail.outlook.com'
    # nor for an assistant or a schedule that has a password set
    expect { FDB::Tracker.send_all(state, 1, 'app-password-for-test') }.to raise_error(FDB::Errors::Oops)
    expect(seen['host']).to be_nil
    expect(Pathname(FDB::Pages.write_send_page(state)).read).to include('does nothing'), 'the send page says what to do when the mail app button fails'
  end

  # Self-hosted mail often takes letters only on 465 (implicit TLS, SMTPS); FDB_SMTP_SSL=1 asks for it on any other port.
  it 'encrypts port 465 from the first byte' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.org', '', '', '', 'other')
    FDB::Roster.import_registry(state, registry)
    FDB::Tracker.prepare(state, 2)
    [[{ 'FDB_SMTP_PORT' => '465' }, 465], [{ 'FDB_SMTP_PORT' => '2465', 'FDB_SMTP_SSL' => '1' }, 2465]].each do |settings, port|
      seen = mail_server
      ENV.update({ 'FDB_SMTP_HOST' => 'mail.example.org' }.merge(settings))
      FDB::Tracker.send_all(state, 1, 'app-password-for-test')
      %w[FDB_SMTP_HOST FDB_SMTP_PORT FDB_SMTP_SSL].each { |key| ENV.delete(key) }
      expect(seen['host']).to eq(['mail.example.org', port])
      expect(seen['implicit']).to be(true)
      expect(seen['tls'].verify_mode).to eq(OpenSSL::SSL::VERIFY_PEER), 'the server is checked before the password is given'
      expect(seen['tls'].verify_hostname).to be(true)
      expect(seen['login']).to eq(['avery@example.org', 'app-password-for-test'])
      expect(seen['messages'].size).to eq(1)
    end
  end

  it 'never gives the mail server the name of the computer' do
    smtp = instance_double(Net::SMTP)
    allow(Net::SMTP).to receive(:new).with('smtp.example.com', 587).and_return(smtp)
    allow(smtp).to receive(:open_timeout=)
    allow(smtp).to receive(:read_timeout=)
    context = FDB::MailSettings.context({})
    expect(smtp).to receive(:enable_starttls).with(context)
    expect(smtp).to receive(:start).with(helo: 'localhost')
    FDB::Outbound::SMTPConnection.new('smtp.example.com', 587, implicit: false, context: context)
  end

  it 'sends through an encrypted, checked connection and records each letter' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@gmail.com', 'Sampleville', 'CA', 'USA', 'california')
    FDB::Roster.import_registry(state, registry)
    FDB::Tracker.prepare(state, 3)
    seen = mail_server
    done = FDB::Tracker.send_all(state, 20, 'app-password-for-test')
    expect(seen['host']).to eq(['smtp.gmail.com', 587])
    expect(seen['tls']).to be_a(OpenSSL::SSL::SSLContext)
    expect(seen['tls'].verify_mode).to eq(OpenSSL::SSL::VERIFY_PEER), 'the server is checked before the password is given'
    expect(seen['tls'].verify_hostname).to be(true)
    expect(seen['login']).to eq(['avery@gmail.com', 'app-password-for-test'])
    expect(seen['messages'].size).to eq(3)
    first = seen['messages'][0]
    expect(first['From']).to eq('avery@gmail.com')
    expect(first['To']).to eq('privacy@broker1.example.com')
    expect(first['Date'] && first['Message-ID'].end_with?('@gmail.com>')).to be_truthy, 'mail with no Date or Message-ID is spam'
    expect(first.content).to include('1798.105')
    expect(done.size).to eq(3)
    expect(state['requests'].values.map { |r| r['state'] }.uniq).to eq(['sent'])
    expect(home.join('state.json').read).not_to include('app-password-for-test'), 'the password is never saved'
    expect(FDB::Tracker.send_all(state)).to eq([]), 'nothing is sent twice'
  end

  it 'never sends a second copy when the connection is lost half way' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@gmail.com', '', '', '', 'other')
    FDB::Roster.import_registry(state, registry)
    FDB::Tracker.prepare(state, 5)
    seen = mail_server(fail_after: 2)
    expect { FDB::Tracker.send_all(state, 20, 'x') }.to raise_error(FDB::Errors::Oops, /2 sent and recorded/)
    states = FDB::Storage.load['requests'].values.map { |r| r['state'] }.sort
    expect(states).to eq(['draft'] * 3 + ['sent'] * 2), 'the two that went are saved as sent'
    again = mail_server
    FDB::Tracker.send_all(state, 20, 'x')
    expect(again['messages'].size).to eq(3), 'only the three that never went are sent'
    expect(again['messages'].map { |m| m['To'] } & seen['messages'].map { |m| m['To'] }).to eq([])
  end

  it 'treats an address the mail server refuses as a bounce, and still sends the rest' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@gmail.com', '', '', '', 'other')
    FDB::Roster.import_registry(state, registry)
    made = FDB::Tracker.prepare(state, 4)
    dead = state['brokers'][made[1]['broker']]['email']
    seen = mail_server(refuse: [dead])
    done = FDB::Tracker.send_all(state, 20, 'x')
    expect(seen['messages'].size).to eq(3), 'one refused address never holds up the others'
    expect(done).to include(made[1]['ref'] + ' (bounced: ' + dead + ' does not exist)')
    expect(%w[form bounced]).to include(state['requests'][made[1]['ref']]['state']), 'handled like a bounce reply'
    expect(FDB::Tracker.send_all(state, 20, 'x')).to eq([]), 'and never tried again'
  end

  it 'never puts a long letter in a link that mail programs cut short' do
    profile = { 'name' => 'Alexandria Montgomery-Fitzgerald', 'email' => 'alexandria.montgomery@example.com', 'city' => 'Sault Ste. Marie',
                'region' => 'Ontario', 'country' => 'Canada' }
    broker = { 'name' => 'Example Data Broker Holdings International LLC', 'email' => 'privacy@broker.example.com' }
    FDB::Laws::LAW_TEXT.each_key do |law|
      subject, body = FDB::Templates.first_letter(profile, broker, law, 'req-1a2b3c4d')
      link, paste = FDB::Pages.mail_link(broker['email'], subject, body)
      expect(link.length).to be <= FDB::Pages::MAILTO_LIMIT, law
      expect(paste).to eq(!link.include?('body=')), law
      expect(link).to include(FDB::Pages.quote(subject)), law
    end
    link, paste = FDB::Pages.mail_link('p@b.example.com', 'Short', 'Short letter.')
    expect([paste, link.include?('body=Short%20letter.')]).to eq([false, true])
    person('canada_other')
    FDB::Tracker.prepare(state, 1)
    expect(Pathname(FDB::Pages.write_send_page(state)).read).to include('too long for some mail apps')
  end

  it 'refuses an invalid SMTP port' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@gmail.com', '', '', '', 'california')
    %w[abc 0 99999].each do |bad|
      ENV['FDB_SMTP_PORT'] = bad
      expect { FDB::Outbound.smtp_send(state['profile'], [], 'pw') }.to raise_error(FDB::Errors::Oops), bad
    end
  end

  describe 'broker addresses' do
    # A mail server that takes the message and answers with what it refused, as a server with several recipients does.
    def answering_server(&answer)
      server = Object.new
      server.define_singleton_method(:login) { |*| nil }
      server.define_singleton_method(:close) { nil }
      server.define_singleton_method(:send_message, &answer)
      allow(FDB::Outbound).to receive(:smtp_factory).and_return(->(*, **) { server })
      allow(FDB::Outbound).to receive(:pause).and_return(->(_seconds) {})
      ENV['FDB_SMTP_HOST'] = 'smtp.example.net'
    end

    it 'writes each broker from its own address on your domain' do
      FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california', '', false, '@OptOut.Example.net')
      FDB::Roster.import_registry(state, registry)
      letters = FDB::Tracker.prepare(state, 2)
      froms = {}
      letters.each do |request|
        sender = FDB::Person.for_broker(state['profile'], state['brokers'][request['broker']])['email']
        froms[request['broker']] = sender
        expect(sender).to end_with('@optout.example.net')
        expect(request['body']).to include('Email address: avery@example.com'), 'brokers find you by the real address'
        expect(request['body']).not_to include('Email address: ' + sender), 'the alias is never a detail to find you by'
        expect(request['body']).to include('I am writing from ' + sender + ', an address I use only for privacy requests')
        expect(File.read(request['draft'], encoding: 'UTF-8')).to include('From: ' + sender)
      end
      expect(froms.values.uniq.size).to eq(2), 'no two brokers share an address'
      seen = mail_server
      ENV['FDB_SMTP_HOST'] = 'smtp.example.net'
      FDB::Tracker.send_all(state, 2, 'app-password-for-test')
      expect(seen['login'][0]).to eq('avery@example.com'), 'you sign in as yourself'
      expect(seen['messages'].map { |m| m['From'] }.sort).to eq(froms.values.sort)
      expect(seen['messages'].all? { |m| m['Message-ID'].end_with?('@optout.example.net>') }).to be(true)
      expect(seen['messages'].all? { |m| m['Bcc'] == 'avery@example.com' }).to be(true), 'you get your own copy'
    end

    it 'changes nothing without a domain, and refuses a bad domain' do
      person
      expect(FDB::Person.for_broker(state['profile'], { 'name' => 'Spokeo, Inc.' })).to equal(state['profile'])
      named = lambda do |name|
        FDB::Person.for_broker(FDB::Person.set_profile(state, 'A B', 'a@example.com', '', '', '', 'australia', '', false, 'o.example.net'), { 'name' => name })['email']
      end
      expect(named.call('Spokeo, Inc.')).to eq('spokeo@o.example.net')
      expect(named.call('BeenVerified, LLC and its subsidiaries and affiliates')).to eq('beenverified@o.example.net')
      expect(named.call('Cotality Australia (RP Data Pty Ltd, formerly CoreLogic)')).to eq('cotality-australia-rp@o.example.net')
      several = FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'australia', ' a@example.org,b@example.net ', false, 'optout.example.net')
      expect(FDB::Person.own_emails(several)).to eq(['avery@example.com', 'a@example.org', 'b@example.net'])
      expect(FDB::Person.for_broker(several, { 'name' => 'x' })['email2']).to eq('avery@example.com, a@example.org, b@example.net')
      expect { FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'australia', 'a@example.org, AVERY@example.com') }.to raise_error(FDB::Errors::Oops)
      expect { FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'california', '', false, 'not a domain') }.to raise_error(FDB::Errors::Oops)
    end

    it 'still counts a dead broker address as a bounce when your copy goes' do
      FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'australia', '', false, 'optout.example.net')
      FDB::Roster.import_registry(state, registry)
      request = FDB::Tracker.prepare(state, 1)[0]
      dead = state['brokers'][request['broker']]['email']
      answering_server { |_message| { dead => [550, 'no such user'] } } # Bcc accepted, broker refused
      done = FDB::Tracker.send_all(state, 1, 'pw')
      expect(done[0]).to include('bounced')
      expect(state['requests'][request['ref']]['state']).not_to eq('sent')
    end

    # Issue 139: Posteo refuses a new account's 51st email in an hour at the recipient, the step at which a server says
    # an address does not exist. That is your limit, not a dead broker: the run stops, what went out is recorded, no
    # request is marked bounced, and the next run sends the rest.
    it 'stops the run at your provider\'s sending limit and marks no address dead' do
      FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', '', '', '', 'other')
      FDB::Roster.import_registry(state, registry)
      made = FDB::Tracker.prepare(state, 4)
      seen = { 'messages' => [], 'allowed' => 2 }
      answering_server do |message|
        if seen['messages'].size >= seen['allowed']
          raise FDB::Outbound::SMTPRecipientsRefused.new({ message['To'] => [521, 'Spamschutz: Der Versand ist auf 50 E-Mails pro Stunde begrenzt.'] })
        end

        seen['messages'] << message
        {}
      end
      expect { FDB::Tracker.send_all(state, 20, 'pw') }.to raise_error(FDB::Errors::Oops) do |stopped|
        expect(stopped.message).to include('2 sent and recorded')
        expect(stopped.message).to include('limits how many emails')
        expect(stopped.message).to include('begrenzt')
      end
      states = made.map { |r| state['requests'][r['ref']]['state'] }
      expect(states.count('sent')).to eq(2)
      expect(states).not_to include('bounced')
      expect(states).not_to include('form'), 'a limit is not a dead address, so nothing moves to the form'
      seen['allowed'] = 99 # an hour later
      expect(FDB::Tracker.send_all(state, 20, 'pw').size).to eq(2)
      expect(seen['messages'].size).to eq(4), 'each letter went out once'
      # Refused before anything went out, it is still said plainly (the person, or an AI over MCP, reads it).
      seen['allowed'], seen['messages'] = 0, []
      expect(FDB::Tracker.prepare(state, 1)).not_to be_empty
      expect { FDB::Tracker.send_all(state, 20, 'pw') }.to raise_error(FDB::Errors::Oops, /limits how many emails/)
      # A dead address said in other words is still a bounce, and a 4xx is always a wait.
      expect(FDB::Outbound.sending_limit([550, '5.1.1 The email account that you tried to reach does not exist'])).to be(false)
      expect(FDB::Outbound.sending_limit([550, '5.4.5 Daily user sending limit exceeded.'])).to be(true)
      expect(FDB::Outbound.sending_limit([421, '4.7.0 Try again later'])).to be(true)
      expect(FDB::Outbound.sending_limit(nil)).to be(false)
    end
  end
end
