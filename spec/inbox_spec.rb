# frozen_string_literal: true

# Reading replies from the person's own mailbox, through a stand-in mail server.
RSpec.describe 'reading the inbox' do
  # A plain message, as a mail program writes one. Left-out headers are left out.
  def raw_mail(sender, subject, body, ident = nil, markup: false, headers: {})
    lines = []
    lines << 'From: ' + sender if sender
    lines << 'Subject: ' + subject if subject
    lines << 'Message-ID: ' + ident if ident
    headers.each { |name, value| lines << name + ': ' + value }
    lines += ['MIME-Version: 1.0', 'Content-Type: text/' + (markup ? 'html' : 'plain') + '; charset="utf-8"', 'Content-Transfer-Encoding: 8bit']
    (lines.join("\r\n") + "\r\n\r\n" + body + "\r\n").b
  end

  # A message with a text part and a copy of the headers of the letter it is about, as a bounce carries one.
  def with_headers_copy(sender, subject, ident, text, copy)
    ['From: ' + sender, 'Subject: ' + subject, 'Message-ID: ' + ident, 'MIME-Version: 1.0', 'Content-Type: multipart/mixed; boundary="part"', '',
     '--part', 'Content-Type: text/plain; charset="utf-8"', '', text, '--part', 'Content-Type: text/rfc822-headers', 'Content-Disposition: attachment', '',
     copy, '--part--', ''].join("\r\n").b
  end

  # A stand-in for the mailbox. `folders` maps each folder to {number => raw message, or nil for one whose body never
  # comes back}; `heads` gives the header lines for a message with no body. Records what the tool asks of it.
  def mailbox(folders, calls: [], heads: {}, arrived: {}, search: nil, body_fails: [])
    box = Object.new
    open = nil
    box.define_singleton_method(:login) do |user, password|
      calls << [:login, user, password]
      raise FDB::Inbound::MailboxError, 'AUTHENTICATIONFAILED' unless password == 'app-password-for-test'
    end
    box.define_singleton_method(:select_readonly) do |folder|
      calls << [:select, folder]
      FDB::Inbound.utf7_folder(folder).encode('ASCII') # the name goes out as ASCII, as on a real connection
      open = folders[folder]
      !open.nil?
    end
    box.define_singleton_method(:search_since) do |day|
      calls << [:search, day]
      search.nil? || search.call(day) ? open.keys.sort : []
    end
    box.define_singleton_method(:fetch_headers) do |numbers|
      calls << [:fetch, :headers]
      numbers.map do |number|
        raw = open[number] || heads.fetch(number, '').b
        [number, raw.split(/\r?\n\r?\n/, 2)[0] + "\r\n\r\n", arrived.fetch(number, FDB::Clock.now)]
      end
    end
    box.define_singleton_method(:fetch_message) do |number|
      calls << [:fetch, number]
      raise Timeout::Error, 'timed out' if body_fails.include?(number)

      open[number]
    end
    box.define_singleton_method(:logout) { calls << [:logout] }
    lambda do |host, _port, implicit:, context:|
      calls << [:connect, host, !context.nil?]
      box
    end
  end

  # The usual mailbox: everything in the inbox, filed under the request each message is about.
  def imap_server(boxes, calls = [], **options)
    flat = boxes.values.reduce({}, :merge)
    # A message whose body never comes back still has headers: its subject names the request it is filed under.
    heads = boxes.flat_map { |ref, per_ref| per_ref.keys.map { |number| [number, 'Subject: Re: ' + ref] } }.to_h
    mailbox({ 'INBOX' => flat }, calls: calls, heads: heads, **options)
  end

  def inbox(connect, password = 'app-password-for-test', **options)
    FDB::Inbound.inbox(state, password, connect: connect, **options)
  end

  it 'reads replies a mail rule filed in another folder, and names a missing folder' do
    request = sent_request('california')
    broker = state['brokers'][request['broker']]
    filed = { 1 => raw_mail('Privacy Team <noreply@' + broker['email'].split('@')[1] + '>', 'Re: ' + request['subject'], 'Your information has been deleted.', '<filed@example.com>') }
    calls = []
    connect = mailbox({ 'INBOX' => {}, 'Brokers' => {}, 'Données' => filed, 'Broker Replies' => {} }, calls: calls)
    selected = -> { calls.select { |call| call[0] == :select }.map(&:last) }
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    expect(inbox(connect)).to eq([]), 'unset, only INBOX is read'
    expect(selected.call).to eq(['INBOX'])
    ENV['FDB_IMAP_FOLDERS'] = 'INBOX, Brokers ,Missing,Données,Broker Replies'
    missing = []
    expect(inbox(connect, missing: missing).map { |item| item['kind'] }).to eq(['done'])
    expect(request['state']).to eq('done')
    expect(selected.call[1..]).to eq(['INBOX', 'Brokers', 'Missing', 'Données', 'Broker Replies'])
    expect(missing).to eq(['Missing']), 'a folder the server does not have is named, and the rest are still read'
    expect(inbox(connect)).to eq([]), 'a filed reply is read once'
  end

  it 'never reads your copy of a letter sent from a per-broker address as their reply' do
    request = sent_request('california')
    broker = state['brokers'][request['broker']]
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california', '', false, 'optout.example.net')
    alias_address = FDB::Person.for_broker(state['profile'], broker)['email']
    # Your Bcc copy, filed by a rule in a folder FDB_IMAP_FOLDERS names, quotes the letter: read as theirs it would answer it.
    copy = { 1 => raw_mail(alias_address, request['subject'], request['body'], '<copy@optout.example.net>') }
    ENV.update('FDB_IMAP_HOST' => 'imap.example.com', 'FDB_IMAP_FOLDERS' => 'INBOX,Requests')
    expect(inbox(mailbox({ 'INBOX' => {}, 'Requests' => copy }))).to eq([])
    expect(request['state']).to eq('sent')
  end

  it 'sends a folder name as IMAP takes it' do
    # the last is RFC 3501's own example
    [%w[INBOX INBOX], %w[Données Donn&AOk-es], %w[A&B A&-B], ['Broker Replies', '"Broker Replies"'], ['~peter/mail/日本語/台北', '~peter/mail/&ZeVnLIqe-/&U,BTFw-']].each do |name, wire|
      expect(FDB::Inbound.imap_folder(name)).to eq(wire), name
    end
  end

  it 'names in the inbox command a folder it could not find' do
    sent_request('california')
    allow(FDB::Inbound).to receive(:inbox) do |_state, _password = nil, **options|
      options[:missing] << 'Brokres'
      []
    end
    ENV.update('FDB_SMTP_PASS' => 'app-password-for-test', 'FDB_IMAP_HOST' => 'imap.example.com')
    out = output_of { FDB::Commands.do_inbox(state) }
    expect(out).to include('No new replies.')
    expect(out).to include(FDB::Inbound::MISSING_FOLDERS + 'Brokres')
  end

  it 'reads replies from the person\'s own mailbox without changing it' do
    request = sent_request('california')
    ref = request['ref']
    domain = state['brokers'][request['broker']]['email'].split('@')[1]
    draft = FDB::Tracker.prepare(state, 1)[0]
    box = { 1 => raw_mail('Privacy Team <noreply@' + domain + '>', 'Re: ' + request['subject'], '<p>Your information <b>has&nbsp;been deleted</b>. We&#39;re done.</p>', '<one@example.com>', markup: true),
            2 => raw_mail('helper@somewhere-else.example', 'Re: ' + request['subject'], 'Please send a copy of your passport.', '<two@example.com>'),
            3 => raw_mail(state['profile']['email'], request['subject'], 'my own letter', '<three@example.com>'),
            4 => nil } # a match whose body never comes back
    calls = []
    connect = imap_server({ ref => box }, calls)
    expect { inbox(connect) }.to raise_error(FDB::Errors::Oops), 'a provider it does not know is said so, not guessed'
    expect(calls).to eq([])
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    expect { inbox(connect, 'wrong') }.to raise_error(FDB::Errors::Oops)
    found = inbox(connect)
    expect(found.map { |item| item['kind'] }).to eq(%w[done stranger])
    expect(request['state']).to eq('done'), "the reply from the broker's own domain was acted on; the stranger's was not"
    expect(found[1]['meaning']).to include('somewhere-else.example')
    # It only looks: the folder is opened read-only, and only one search is made, for mail since the first letter.
    expect(calls).to include([:select, 'INBOX'])
    expect(calls.select { |call| call[0] == :search }).to eq([[:search, FDB::Inbound.imap_day(request['sent_at'])]]),
                                                         'one search a look, for mail since the first letter; the matching is done here'
    expect(calls.select { |call| call[0] == :fetch && call[1] != :headers }.map(&:last)).to eq([1, 2, 4]), 'only the matches are downloaded, and not your own letter'
    expect(calls.select { |call| call[0] == :connect }.all? { |call| call[2] }).to be(true)
    expect(calls.inspect).not_to include(draft['ref'])
    # A second look reads nothing twice.
    expect(inbox(connect)).to eq([])
    expect(JSON.generate(state)).not_to include('app-password-for-test')
  end

  it 'still reads a bounce, and a reply that drops the reference' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california') # only the brokers below
    (1..3).each { |n| state['brokers']["b-#{n}"] = { 'name' => "Broker #{n}", 'email' => "privacy@broker#{n}.example.com", 'website' => "https://broker#{n}.example.com" } }
    state['brokers']['b-4'] = { 'name' => 'Broker 1 Again', 'email' => 'other@broker1.example.com', 'website' => 'https://broker1.example.com' } # once privacy@broker4, corrected
    state['brokers']['b-5'] = { 'name' => 'Free Mail Broker', 'email' => 'brokerfive@freemail.example.com', 'website' => '' }
    made = FDB::Tracker.prepare(state, 10).to_h { |r| [r['broker'], r] }
    FDB::Tracker.mark_sent(state, made.values.map { |r| r['ref'] })
    dead, quiet = made['b-2'], made['b-3']
    state['brokers']['b-2']['website'] = '' # no form to fall back on, so the bounce closes the request

    daemon = 'Mail Delivery Subsystem <mailer-daemon@mail.example.com>'
    bounce = with_headers_copy(daemon, 'Delivery Status Notification (Failure)', '<bounce@example.com>',
                               "Address not found. Your message wasn't delivered to privacy@broker2.example.com because the address couldn't be found.",
                               "From: x\r\nSubject: " + dead['subject'])
    reply = raw_mail('privacy@broker3.example.com', 'Identity Verification Required',
                     "Please respond to this email with a copy of your driver's license or passport.\n\n> Subject: " + quiet['subject'], '<reply@example.com>')
    # Mail from the broker's domain that does not name the request may be about something else entirely.
    receipt = raw_mail('orders@broker3.example.com', 'Your order', 'Your payment has been processed. Thank you for shopping with us.', '<receipt@example.com>')
    # A server still trying says so in its delivery report; it has not given up.
    delay = ("From: #{daemon}\nSubject: Delivery Status Notification (Delay)\nMessage-ID: <delay@example.com>\n" \
             "MIME-Version: 1.0\nContent-Type: multipart/report; report-type=delivery-status; boundary=\"b\"\n\n" \
             "--b\nContent-Type: text/plain\n\nDelivery incomplete. There was a temporary problem delivering your message to privacy@broker3.example.com. Gmail will retry for 46 more hours.\n" \
             "--b\nContent-Type: message/delivery-status\n\nReporting-MTA: dns; mail.example.com\n\nFinal-Recipient: rfc822; privacy@broker3.example.com\nAction: delayed\nStatus: 4.4.1\n" \
             "--b\nContent-Type: text/rfc822-headers\n\nTo: privacy@broker3.example.com\nSubject: " + quiet['subject'] + "\n--b--\n").b
    # Outlook's bounce carries the letter's subject, so the reference search finds it; it still must name the address in use now.
    outlook = raw_mail('postmaster@outlook.example.com', 'Undeliverable: ' + made['b-4']['subject'], "Your message to privacy@broker4.example.com couldn't be delivered.", '<outlook@example.com>')
    # A bounce from before the letter was sent again to a corrected address names the old address. It is not a bounce of this letter.
    old = with_headers_copy(daemon, 'Delivery Status Notification (Failure)', '<old-bounce@example.com>',
                            "Address not found. Your message wasn't delivered to privacy@broker4.example.com because the domain couldn't be found.",
                            "From: x\r\nTo: privacy@broker4.example.com\r\nSubject: " + made['b-4']['subject'])
    # Mail from a domain two open requests share, from a free mail domain, or from before the letter, names nobody.
    named_nobody = [['news@broker1.example.com', '<shared@example.com>'], ['brokerfive@freemail.example.com', '<free@example.com>'], ['privacy@broker3.example.com', '<early@example.com>']]
                   .map { |sender, ident| raw_mail(sender, 'Your data has been deleted', 'Your data has been deleted.', ident) }
    box = { 5 => outlook, 6 => old, 7 => bounce, 8 => reply, 9 => receipt, 10 => delay, 11 => named_nobody[0], 12 => named_nobody[1], 13 => named_nobody[2] }
    calls = []
    connect = mailbox({ 'INBOX' => box }, calls: calls, arrived: { 13 => dead['sent_at'] - 3 * FDB::Clock::DAY }, # a server's search by day can still return it
                                          search: ->(day) { day == FDB::Inbound.imap_day(dead['sent_at']) })
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    stub_const('FuckDataBrokers::Inbound::SHARED_MAIL', FDB::Inbound::SHARED_MAIL + ['freemail.example.com'])
    found = inbox(connect)
    expect(found.map { |item| [item['ref'], item['kind']] }).to eq([[dead['ref'], 'bounced'], [quiet['ref'], 'wants_id'], [quiet['ref'], 'unconfirmed'], [quiet['ref'], 'delayed']])
    expect(dead['state']).to eq('bounced'), 'the bounce is matched by the copy of the letter it carries'
    expect(found[1]['answer']['body']).to include('I do not agree to send one'), 'the reply that names the request only in its quote is answered like any other'
    expect([found[2]['reads_as'], found[2]['answer']]).to eq(['done', nil])
    expect(%w[done bounced]).not_to include(quiet['state']), 'neither the delay nor the receipt closed the request'
    fetched = calls.select { |call| call[0] == :fetch }.map(&:last)
    expect(fetched & [11, 12, 13]).to eq([]), 'a shared domain, a free mail domain and mail from before the letter are not downloaded'
    expect(calls.count { |call| call[0] == :search }).to eq(1)
    before = calls.count { |call| call[0] == :fetch }
    expect(inbox(connect)).to eq([]), 'nothing is read twice'
    expect(calls.select { |call| call[0] == :fetch }.drop(before)).to eq([[:fetch, :headers]]),
                                                                      'nor downloaded twice, not even a bounce of an old address: only the header list is asked for again'
    expect(%w[bounced form]).not_to include(made['b-4']['state']), 'the old bounce left the corrected letter alone'
    expect(FDB::Inbound.imap_day(FDB::Clock::DAY)).to eq('01-Jan-1970'), 'a server dates mail in its own timezone, so the search starts a day early'
  end

  it 'reads several messages with no Message-ID without blocking or repeating' do
    request = sent_request('california')
    domain = state['brokers'][request['broker']]['email'].split('@')[1]
    box = { 1 => raw_mail('privacy@' + domain, 'Re: ' + request['subject'], 'We have received your request. Ticket 101.', nil,
                          headers: { 'Date' => 'Mon, 30 Nov 2026 10:00:00 +0000', 'X-Server-Tag' => 'fetch-1' }),
            2 => raw_mail('privacy@' + domain, 'Re: ' + request['subject'], 'Your information has been deleted.', '   ', headers: { 'Date' => 'Mon, 30 Nov 2026 10:05:00 +0000' }) }
    connect = imap_server({ request['ref'] => box })
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    expect(inbox(connect).map { |item| item['kind'] }).to eq(%w[received done])
    expect(request['state']).to eq('done')
    expect(state['read']).not_to include('None')
    expect(state['read'].size).to eq(2)
    expect(state['read'].all? { |ident| ident.start_with?('sha256:') }).to be(true)
    box[1] = raw_mail('privacy@' + domain, 'Re: ' + request['subject'], 'We have received your request. Ticket 101.', nil,
                      headers: { 'Date' => 'Mon, 30 Nov 2026 10:00:00 +0000', 'X-Server-Tag' => 'fetch-2' })
    expect(inbox(connect)).to eq([])
  end

  # A mailbox that goes quiet after a refusal was read must not make the next run read that refusal again: the answer
  # already sent would then count as ignored, and a second refusal and a final notice would follow.
  it 'keeps the mail it already read when a run stops partway' do
    request = sent_request('california')
    broker = state['brokers'][request['broker']]
    domain = broker['email'].split('@')[1]
    quiet = [2] # the messages whose body the server never delivers
    connect = imap_server({ request['ref'] => {
                            1 => raw_mail('privacy@' + domain, 'Re: ' + request['subject'], "Please respond to this email with a copy of your driver's license or passport.", '<first@example.com>'),
                            2 => raw_mail('privacy@' + domain, 'Re: ' + request['subject'], 'We have received your request. Ticket 101.', '<second@example.com>')
                          } }, body_fails: quiet)
    ENV.update('FDB_IMAP_HOST' => 'imap.example.com', 'FDB_SMTP_HOST' => 'mail.example.com')
    expect { inbox(connect) }.to raise_error(Timeout::Error)
    expect(request['answers']).to eq(['wants_id']), 'the first message was read and answered'
    expect(request['state']).to eq('answered')
    expect(state['read']).to eq(['<first@example.com>']), 'it is recorded as read although the run stopped'
    expect(state['mail'].map { |item| item['label'] }).to eq(['answer-wants_id'])

    seen = mail_server
    FDB::Tracker.send_all(state, 10, 'app-password-for-test')
    expect(seen['messages'].map { |message| message['To'] }).to eq([broker['email']]), 'the answer went out'
    expect(state['mail']).to eq([])

    quiet.clear
    expect(inbox(connect).map { |item| item['kind'] }).to eq(['received']), 'only the message the first run never got is read now'
    expect(request['answers']).to eq(['wants_id']), 'the refusal is not counted a second time'
    expect(request['state']).to eq('answered')
    expect(request).not_to include('notice_due')
    expect(state['mail']).to eq([]), 'no final notice is queued'
    expect(state['read']).to eq(['<first@example.com>', '<second@example.com>'])
  end

  it 'never matches empty domains' do
    person('california')
    state['brokers']['form-only'] = { 'name' => 'Form Only Broker Inc', 'email' => '', 'website' => 'https://formonly.example.com' }
    sheet = FDB::Tracker.prepare_forms(state, 1)[0]
    FDB::Tracker.mark_sent(state, [sheet['ref']])
    emailed = FDB::Tracker.prepare(state, 1)[0]
    FDB::Tracker.mark_sent(state, [emailed['ref']])
    deleted = 'Your information has been deleted.'
    connect = imap_server({
                            sheet['ref'] => { 1 => raw_mail(nil, 'Re: ' + sheet['subject'], deleted, '<no-from-form@example.com>'),
                                              2 => raw_mail('someone@other.example.com', 'Re: ' + sheet['subject'], deleted, '<stranger-form@example.com>') },
                            emailed['ref'] => { 3 => raw_mail(nil, 'Re: ' + emailed['subject'], deleted, '<no-from-mail@example.com>') }
                          })
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    found = inbox(connect)
    expect(found.map { |item| item['kind'] }).to eq(%w[stranger stranger stranger])
    expect([sheet['state'], emailed['state']]).to eq(%w[sent sent])
    expect(found[0]['meaning']).to include('an unknown address')
  end

  # The broker's address written into the name in front of <...>, or a domain that only starts like theirs, is someone
  # else: such mail once closed a request as done.
  it 'changes nothing for a sender that only looks like the broker' do
    request = sent_request('california')
    broker = state['brokers'][request['broker']]
    domain = broker['email'].split('@')[1]
    deleted = 'We have deleted your personal information.'
    connect = imap_server({ request['ref'] => {
                            1 => raw_mail('"' + broker['email'] + '" <thief@collector.example.net>', 'Re: ' + request['subject'], deleted, '<name@x.example>'),
                            2 => raw_mail('privacy@' + domain + '_x.collector.example.net', 'Re: ' + request['subject'], deleted, '<alike@x.example>'),
                            3 => raw_mail('Their Privacy Team <PRIVACY@' + domain.upcase + '>', 'Re: ' + request['subject'], deleted, '<real@x.example>')
                          } })
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    found = inbox(connect)
    expect(found.map { |item| item['kind'] }).to eq(%w[stranger stranger done]), "only the broker's own address, inside <...>, is the broker"
    expect(found[0]['meaning']).to include('thief@collector.example.net'), 'the person is told who really wrote'
    expect(request['state']).to eq('done')
  end

  # Anyone can write "mailer-daemon" in front of their own domain, and a bounce closes a request. So a bounce is
  # believed only when it carries the ID the letter went out with, or comes from your own provider's mail server or from
  # the broker's own domain. Any other is listed for you and changes nothing. Mail that cannot be read is listed too, and
  # the rest is still read.
  it 'believes a bounce only from your provider, from the broker, or with the letter\'s ID' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.org', 'Sampleville', 'CA', 'USA', 'california')
    (1..5).each { |n| state['brokers']["b-#{n}"] = { 'name' => "Broker #{n}", 'email' => "privacy@broker#{n}.example.com", 'website' => '' } } # no form: a believed bounce closes it
    made = FDB::Tracker.prepare(state, 10).to_h { |r| [r['broker'], r] }
    ENV['FDB_SMTP_HOST'] = 'mail.example.org'
    seen = mail_server
    FDB::Tracker.send_all(state, 10, 'app-password-for-test')
    went = seen['messages'].to_h { |message| [message['To'], message['Message-ID']] }
    expect(made['b-2']['sent_ids']).to eq([went['privacy@broker2.example.com']]), 'the ID each letter went out with is kept'
    bounce = lambda do |sender, key, carries_id: false|
      to, request = state['brokers'][key]['email'], made[key]
      copy = "To: #{to}\nSubject: #{request['subject']}\n" + (carries_id ? "Message-ID: #{request['sent_ids'][0]}\n" : '')
      ("From: #{sender}\nSubject: Undelivered Mail Returned to Sender\nMessage-ID: <#{key}@bounce.example>\nMIME-Version: 1.0\n" \
       "Content-Type: multipart/report; report-type=delivery-status; boundary=\"b\"\n\n" \
       "--b\nContent-Type: text/plain\n\nYour message to #{to} could not be delivered: the address does not exist.\n" \
       "--b\nContent-Type: message/delivery-status\n\nFinal-Recipient: rfc822; #{to}\nAction: failed\nStatus: 5.1.1\n" \
       "--b\nContent-Type: text/rfc822-headers\n\n#{copy}--b--\n").b
    end
    odd = ("From: privacy@broker5.example.com\nSubject: Re: #{made['b-5']['subject']}\nMessage-ID: <odd@broker5.example>\n" \
           "Content-Type: text/plain; charset=x-no-such-charset\n\nWe have deleted your data.\n").b
    connect = imap_server({ 'all' => {
                            1 => bounce.call('Mail Delivery System <MAILER-DAEMON@collector.example.net>', 'b-1'), # a stranger's, with no ID
                            2 => odd, # a charset nobody knows: reading it raises
                            3 => bounce.call('Mail Delivery System <mailer-daemon@relay.elsewhere.example>', 'b-2', carries_id: true), # someone else's server, with the ID
                            4 => bounce.call('Mail Delivery Subsystem <mailer-daemon@mx.example.org>', 'b-3'), # your own provider's server
                            5 => bounce.call('postmaster@mx.broker4.example.com', 'b-4') # the broker's own mail server
                          } })
    ENV['FDB_IMAP_HOST'] = 'imap.example.org'
    found = inbox(connect)
    expect(found.map { |item| [item['ref'], item['kind']] }).to eq([[made['b-1']['ref'], 'unconfirmed'], [made['b-5']['ref'], 'unreadable'], [made['b-2']['ref'], 'bounced'],
                                                                    [made['b-3']['ref'], 'bounced'], [made['b-4']['ref'], 'bounced']])
    expect([made['b-1']['state'], made['b-5']['state']]).to eq(%w[sent sent]), "the stranger's bounce and the mail that could not be read changed nothing"
    expect(found[0]['reads_as']).to eq('bounced')
    expect(found[0]['meaning']).to include('collector.example.net'), 'the person is told who really wrote'
    expect(found[1]['meaning']).to include('reply'), 'and how to hand over what could not be read'
    expect(inbox(connect)).to eq([]), 'none of it is read twice'
  end

  it 'never lets a mailbox that cannot be read stop the scheduled run' do
    sent_request('california')
    allow(FDB::Inbound).to receive(:inbox).and_raise(ArgumentError, 'unknown encoding name - x-no-such-charset')
    done = FDB::Tracker.routine(state, 1, read: true)
    expect(done['notes'].any? { |note| note.start_with?('Your mailbox was not read') }).to be(true), done['notes'].inspect
    expect(done).to include('send_page'), 'the rest of the run still happened'
  end

  # The app password goes to the reading server, so a name that only contains "smtp" is never rewritten into another
  # company's domain: mail.smtp2go.com is not mail.imap2go.com.
  it 'keeps the reading server with the sending server\'s company' do
    expect(FDB::Inbound.imap_host({ 'email' => 'avery@gmail.com' })).to eq('imap.gmail.com')
    [%w[smtp.gmail.com imap.gmail.com], %w[smtp.mail.yahoo.com imap.mail.yahoo.com], %w[smtp.mail.me.com imap.mail.me.com],
     %w[mail.example.org mail.example.org], %w[mail.smtp2go.com mail.smtp2go.com], %w[smtp.smtpmail.example imap.smtpmail.example]].each do |sending, reading|
      ENV['FDB_SMTP_HOST'] = sending
      expect(FDB::Inbound.imap_host({ 'email' => 'avery@example.org' })).to eq(reading), sending
    end
  end

  it 'matches a bounce to the request it names, even when the broker domain has another open request and mixed case' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california')
    state['brokers']['b-1'] = { 'name' => 'First Broker', 'email' => 'Privacy@Shared.Example.com', 'website' => '' }
    state['brokers']['b-2'] = { 'name' => 'Second Broker', 'email' => 'Other@Shared.Example.com', 'website' => '' }
    made = FDB::Tracker.prepare(state, 10).to_h { |r| [r['broker'], r] }
    FDB::Tracker.mark_sent(state, made.values.map { |r| r['ref'] })
    # Bounce comes from mailer-daemon@shared.example.com and names b-2 even though b-1 shares that domain.
    bounce = raw_mail('mailer-daemon@shared.example.com', 'Undelivered Mail Returned to Sender',
                      "Could not deliver to Other@Shared.Example.com.\n\nSubject: " + made['b-2']['subject'], '<shared-bounce@example.com>')
    # Domain-matched reply with mixed-case broker email.
    reply = raw_mail('privacy@shared.example.com', 'Your deletion request', "Your information has been deleted.\n\n> Subject: " + made['b-1']['subject'], '<upper-domain@example.com>')
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    found = inbox(imap_server({ made['b-2']['ref'] => { 1 => bounce } }))
    expect(found.map { |item| [item['ref'], item['kind']] }).to eq([[made['b-2']['ref'], 'bounced']])
    expect(made['b-2']['state']).to eq('bounced')
    expect(made['b-1']['state']).to eq('sent'), 'only b-2 bounced; with 1 open request left, domain match now works'
    found = inbox(imap_server({ made['b-1']['ref'] => { 2 => reply } }))
    expect(found.map { |item| [item['ref'], item['kind']] }).to eq([[made['b-1']['ref'], 'done']])
    expect(made['b-1']['state']).to eq('done')
  end

  it 'calls an unreferenced bounce from the broker domain with a single open request unconfirmed' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california')
    state['brokers']['b-1'] = { 'name' => 'Single Broker', 'email' => 'privacy@single.example.com', 'website' => '' }
    request = FDB::Tracker.prepare(state, 1)[0]
    FDB::Tracker.mark_sent(state, [request['ref']])
    bounce = raw_mail('mailer-daemon@single.example.com', 'Undelivered Mail Returned to Sender', 'Your message to privacy@single.example.com could not be delivered.',
                      '<unreferenced-bounce@example.com>')
    ENV['FDB_IMAP_HOST'] = 'imap.example.com'
    found = inbox(imap_server({ request['ref'] => { 1 => bounce } }))
    expect(found.map { |item| [item['ref'], item['kind']] }).to eq([[request['ref'], 'unconfirmed']])
    expect(request['state']).to eq('sent')
  end
end
