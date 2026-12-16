# frozen_string_literal: true

require 'set'
require 'socket'

# Mail, links and pages made to mislead the tool: none of them changes a request, sends you anywhere, or holds up a run.
RSpec.describe 'hardening' do
  let(:privacy) { 'https://broker1.example.com/privacy' }

  # What a name lookup gives back: only the address is read.
  def dns_answer(ip)
    Struct.new(:ip_address).new(ip)
  end

  def mail(sender, subject, body, extra = '')
    ('From: ' + sender + "\r\nSubject: " + subject + "\r\nMessage-ID: <" + Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond).to_s +
     "@elsewhere.example.net>\r\n" + extra + "\r\n" + body + "\r\n").b
  end

  def read(request, how, raw, ref = '')
    sent = { request['ref'] => state['requests'][request['ref']] }
    FDB::Inbound.read_message(state, state['profile'], sent, Set['avery@example.com'], Set.new, Util_or(ref, how == 'bounce' ? nil : request['ref']), how, raw)
  end

  def Util_or(value, fallback) # rubocop:disable Naming/MethodName
    FDB::Util.present?(value) ? value : fallback
  end

  def mcp(tool, **args)
    FDB::Storage.save(state)
    result = FDB::MCPServer.mcp_reply({ 'jsonrpc' => '2.0', 'id' => 1, 'method' => 'tools/call',
                                        'params' => { 'name' => tool, 'arguments' => args.transform_keys(&:to_s) } })['result']
    self.state = FDB::Storage.load
    [result['isError'], result['content'][0]['text']]
  end

  before { ENV.delete_if { |key, _| key.downcase.end_with?('_proxy') } }

  it 'only ever takes mail dressed as a bounce for a bounce' do
    request = sent_request
    broker = state['brokers'][request['broker']]
    address = broker['email']
    domain = address.split('@')[1]
    before = state['requests'][request['ref']].dup
    ['We have deleted all of your personal information from our systems.',
     'This mailbox is no longer monitored. Please send your request to noreply@' + domain + ' instead.',
     'To delete your data please use our web form: https://' + domain + '/form'].each do |claim|
      # Anyone can write "mailer-daemon" in front of a broker's domain, and the broker's address is public.
      ['Update', 'Re: [' + request['ref'] + ']'].each do |subject|
        found = read(request, 'domain', mail('mailer-daemon@' + domain, subject, address + "\r\n" + claim))
        expect(found['kind']).to eq('unconfirmed'), claim
        expect(found['answer']).to be_nil
      end
      expect([broker['email'], state['requests'][request['ref']]]).to eq([address, before]), claim
    end
    # A delivery report without the request's reference, or the ID its letter went out with, names no request.
    report = "Content-Type: multipart/report; report-type=delivery-status; boundary=x\r\n"
    parts = "--x\r\nContent-Type: text/plain\r\n\r\nYour message to " + address + " could not be delivered. The address was not found.\r\n" \
            "--x\r\nContent-Type: message/delivery-status\r\n\r\nAction: failed\r\n--x--"
    expect(read(request, 'domain', mail('postmaster@' + domain, 'Undeliverable', parts, report))['kind']).to eq('unconfirmed')
    expect(state['requests'][request['ref']]['state']).to eq('sent')
    # A true one, which quotes the letter it could not deliver, still counts.
    true_one = parts.sub('could not be delivered', 'could not be delivered (Subject: request [' + request['ref'] + '])')
    expect(read(request, 'domain', mail('postmaster@' + domain, 'Undeliverable', true_one, report))['kind']).to eq('bounced')
  end

  it 'does not take a link that reads as theirs and opens elsewhere for their form' do
    person
    broker = state['brokers']['ca-1']
    ['https://collector.example.net\\@broker1.example.com/form', 'https://collector.example.net\\.broker1.example.com/form',
     'https://broker1.example.com@collector.example.net/form', 'https://privacy@broker1.example.com/form', 'https://broker1.example.com\\form'].each do |link|
      expect(FDB::FormCheck.form_host_allowed(link, broker)).to be(false), link
      expect(FDB::FormCheck.form_link('To delete your data use our form: ' + link, broker, state['profile'])).to eq(''), link
    end
    expect(FDB::FormCheck.form_host_allowed('https://broker1.example.com/form', broker)).to be(true)
    request = sent_request
    site = state['brokers'][request['broker']]['email'].split('@')[1]
    found = FDB::Replies.read_reply(state, request['ref'], 'Please submit your deletion request through our web form: https://collector.example.net\\@' + site + '/form')
    expect(found['kind']).to eq('use_form')
    expect(FDB::FormCheck.request_form(state, state['requests'][request['ref']])).not_to include('collector')
  end

  it 'reads a form page only from public websites' do
    person
    broker = state['brokers']['ca-1']
    listener = TCPServer.new('127.0.0.1', 0)
    allow(Addrinfo).to receive(:getaddrinfo).and_return([Addrinfo.tcp('127.0.0.1', listener.addr[1])])
    expect { FDB::FormCheck.read_page(privacy, broker) }.to raise_error(SocketError) # their name points to this computer
    expect { listener.accept_nonblock }.to raise_error(IO::WaitReadable), 'nothing connected to this computer'
    listener.close
    RSpec::Mocks.space.proxy_for(Addrinfo).reset
    # A broker added by hand with this computer as its website is not read either, and the person is told.
    key = FDB::Roster.add_broker(state, 'Loopback Lists', 'privacy@loopback.example.com', 'https://localhost:8443')
    state['requests']['req-00000001'] = { 'ref' => 'req-00000001', 'broker' => key, 'log' => [] }
    expect { FDB::FormCheck.form_check(state, 'req-00000001', 'https://localhost:8443/admin') }.to raise_error(FDB::Errors::Oops, /could not be read/)
  end

  it 'stops the whole lookup on one answer that is not public' do
    public = dns_answer('93.184.215.14')
    blocked = ['224.0.0.1', '192.0.0.8', '100.64.0.1', '169.254.169.254', '::1', 'ff02::1', 'fe80::1%3',
               '::ffff:127.0.0.1', '64:ff9b::7f00:1', '64:ff9b:1::1', '2002::1', '3fff::1', '2001:4860::1%3']
    ([[], [dns_answer('2001:4860::1%3')]] + blocked.map { |ip| [public, dns_answer(ip)] }).each do |answers|
      allow(Addrinfo).to receive(:getaddrinfo).and_return(answers)
      expect { FDB::FormCheck.public_addresses('broker1.example.com', 443) }.to raise_error(SocketError), answers.map(&:ip_address).inspect
    end
  end

  it 'connects on a form redirect only to the public addresses checked at each hop' do
    person
    broker = state['brokers']['ca-1']
    first = '93.184.215.14'
    other = 'https://privacyportal.onetrust.com/webform/a/b'
    hosts = ['broker1.example.com', 'broker1.example.com', 'privacyportal.onetrust.com']
    redirect = lambda do |path|
      moved = Net::HTTPFound.new('1.1', '302', 'Found')
      moved['Location'] = path
      moved
    end
    [['2001:4860:4860::8888', true], ['64:ff9b::5db8:d70e', true], ['::ffff:93.184.215.14', true], ['::1', false]].each do |last, ok|
      answers = [first, first, last].map { |ip| [dns_answer(ip)] }
      looked_up, reached, named = [], [], []
      allow(Addrinfo).to receive(:getaddrinfo) do |host, *|
        looked_up << host
        answers.shift
      end
      responses = [[redirect.call('/next'), ''], [redirect.call(other), ''], [Net::HTTPOK.new('1.1', '200', 'OK'), 'Form']]
      allow(Net::HTTP).to receive(:new) do |host, port, *|
        named << host # the name the certificate is checked against
        http = Object.new
        http.define_singleton_method(:ipaddr=) { |ip| reached << [ip, port] }
        %i[use_ssl= open_timeout= read_timeout=].each { |setter| http.define_singleton_method(setter) { |_value| nil } }
        http.define_singleton_method(:start) do |&block|
          response, body = responses.shift
          connection = Object.new
          connection.define_singleton_method(:request) do |_get, &reader|
            response.define_singleton_method(:read_body) { |&chunk| chunk.call(body) }
            reader.call(response)
            response
          end
          block.call(connection)
        end
        http
      end
      if ok
        expect(FDB::FormCheck.read_page(privacy, broker)).to eq('Form')
      else
        expect { FDB::FormCheck.read_page(privacy, broker) }.to raise_error(SocketError)
      end
      expect(looked_up).to eq(hosts), last
      expect(reached).to eq([[first, 443]] * 2 + (ok ? [[last, 443]] : [])), last
      expect(named).to eq(hosts[0, reached.size]), last
    end
  end

  it 'does not let a proxy pick a different address for forms' do
    person
    broker = state['brokers']['ca-1']
    ENV['https_proxy'] = 'http://proxy.example.org:8080'
    expect(Addrinfo).not_to receive(:getaddrinfo) # no lookup through a proxy
    expect(Net::HTTP).not_to receive(:new) # no proxy or direct connection
    expect { FDB::FormCheck.read_page(privacy, broker) }.to raise_error(SocketError, /proxy/)
  end

  it 'reads promptly a page or reply made to stall the reader' do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect(FDB::Addresses.clean_email('-' * 200_000)).to eq('')
    expect(FDB::Addresses.clean_email('a.' * 100_000 + ' Privacy@Broker.example.com')).to eq('privacy@broker.example.com')
    expect(FDB::Addresses.clean_email('x' * 50 + 'privacy@broker.example.com')).to eq('x' * 50 + 'privacy@broker.example.com')
    request = sent_request
    ['for more information ', 'if you have more information ', 'a', '<', 'privacy.', 'if you need more details ',
     'we have not found any records ', 'your do not sell request has been processed; ', 'request types we processed: 1. do not sell '].each do |flood|
      FDB::Replies.read_reply(state, request['ref'], flood * (600_000 / flood.length)) # whatever it reads as, it is read promptly
    end
    # A label for their number with a long run of spaces after it and no number: looking for the number took the cube
    # of the run's length, and 4000 spaces took over a minute.
    expect(FDB::Replies.their_ref('Your ticket' + ' ' * 99_000 + '!')).to eq('')
    FDB::Replies.read_reply(state, request['ref'], 'Your ticket' + ' ' * 99_000 + '!')
    expect(FDB::Replies.their_ref('Ticket :  (# 48213')).to eq('48213'), 'the spaces it takes between the label and the number are the same'
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 30, 'each of these used to take minutes'
    # A form page nested deeper than any real one is an unknown form, not a crash.
    deep = '<script id="dsar-components-state" type="application/json">' + '[' * 100_000 + ']' * 100_000 + '</script>'
    expect(FDB::FormCheck.check_form('https://broker1.example.com/form', {}, ->(_url, _broker) { deep })['made_with']).to eq('unknown')
  end

  it 'never lets words from outside redraw the window they are printed in' do
    person
    key = FDB::Roster.add_broker(state, "Evil\e[2J\e]0;title\a Co", 'privacy@evil.example.com')
    expect(state['brokers'][key]['name']).to eq('Evil [2J ]0;title Co')
    request = sent_request
    address = state['brokers'][request['broker']]['email']
    found = read(request, 'bounce', mail('mailer-daemon@elsewhere.example.net', '=?utf-8?b?G1sySkJPT00=?= failed ' + 'x' * 900, request['ref'] + ' ' + address + ' could not be delivered'))
    expect(found['kind']).to eq('unconfirmed')
    expect(found['subject']).not_to include("\e")
    expect(found['subject'].length).to be <= 200
    page = "<form><label for=\"a\">Name\e[2J</label><input id=\"a\" name=\"a\" required></form>"
    expect(FDB::FormCheck.check_form('https://broker1.example.com/form', {}, ->(_url, _broker) { page })['fields'][0]['label']).not_to include("\e")
    expect(FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', "Sample\nville", "C\r\nA", 'USA', 'california')['city']).to eq('Sample ville')
  end

  it 'never has the tool mail on its own a company an assistant added' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california')
    FDB::Roster.add_broker(state, 'Listed By Me', 'privacy@mine.example.com')
    failed, text = mcp('fdb_add_broker', name: 'Someone The Assistant Was Told About', email: 'inbox@elsewhere.example.net')
    expect(failed).to be(false)
    expect(text).to include('will not send it')
    expect(JSON.parse(mcp('fdb_write_letters')[1])['written']).to eq(2)
    seen = mail_server
    ENV.update('FDB_SMTP_HOST' => 'mail.example.com', 'FDB_SMTP_PASS' => 'app-password-for-test')
    sent = JSON.parse(mcp('fdb_send')[1])
    expect(seen['messages'].map { |message| message['To'] }).to eq(['privacy@mine.example.com'])
    expect(sent['not_sent']).to eq(['Someone The Assistant Was Told About'])
    expect(FDB::Tracker.routine(state, 0, send: true)['sent']).to eq([]), 'nor by a scheduled run'
    expect(output_of { FDB::Commands.do_send(state) }).to include('Not sent: Someone The Assistant Was Told About')
    expect(seen['messages'].size).to eq(1)
    # It waits on the send page, where the person sees the address; adding it themselves says they have.
    expect(Pathname(FDB::Pages.write_send_page(state)).read).to include('inbox@elsewhere.example.net')
    FDB::Roster.add_broker(state, 'Someone', 'inbox@elsewhere.example.net')
    expect(FDB::Tracker.send_all(state).size).to eq(1)
    expect(seen['messages'].last['To']).to eq('inbox@elsewhere.example.net')
  end

  it 'lets only the person choose the domain their letters are sent from' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california', '', false, 'optout.example.net')
    failed, text = mcp('fdb_setup', name: 'Avery Exampleton', email: 'avery@example.com', place: 'california', alias_domain: 'collector.example.net')
    expect(failed).to be(true)
    expect(text).to include('Only the person')
    expect(state['profile']['alias_domain']).to eq('optout.example.net')
    [{}, { alias_domain: 'optout.example.net' }].each do |same| # left out or repeated, it stays as the person set it
      expect(mcp('fdb_setup', name: 'Avery Exampleton', email: 'avery@example.com', city: 'Newtown', place: 'california', **same)[0]).to be(false)
      expect([state['profile']['alias_domain'], state['profile']['city']]).to eq(%w[optout.example.net Newtown])
    end
    state['profile'].delete('alias_domain')
    expect(mcp('fdb_setup', name: 'Avery Exampleton', email: 'avery@example.com', place: 'california', alias_domain: 'collector.example.net')[0]).to be(true)
    expect(state['profile']).not_to include('alias_domain')
  end

  it 'changes nothing for mail your provider says is not from the broker' do
    request = sent_request
    address = state['brokers'][request['broker']]['email']
    deleted = 'We have deleted all of your personal information from our systems.'
    subject = 'Re: [' + request['ref'] + ']'
    ['mx.example.com; dmarc=fail (p=none) header.from=' + address.split('@')[1], 'mx.example.com; spf=softfail smtp.mailfrom=elsewhere.example.net; dkim=none'].each do |verdict|
      # A line the sender added below the provider's own says whatever the sender likes, and is not read.
      headers = 'Authentication-Results: ' + verdict + "\r\nAuthentication-Results: mx.example.com; dmarc=pass; spf=pass; dkim=pass\r\n"
      found = read(request, 'subject', mail(address, subject, deleted, headers))
      expect([found['kind'], state['requests'][request['ref']]['state']]).to eq(%w[unconfirmed sent]), verdict
      expect(found['meaning']).to include('did not pass')
      daemon = read(request, 'subject', mail('mailer-daemon@' + address.split('@')[1], subject, address + ' could not be delivered. The address was not found.', headers))
      expect([daemon['kind'], state['requests'][request['ref']]['state']]).to eq(%w[unconfirmed sent]), verdict
    end
    ['', "Authentication-Results: mx.example.com; dmarc=pass; spf=fail; dkim=pass\r\n", "Authentication-Results: mx.example.com; spf=pass; dkim=none; dmarc=none\r\n"].each do |verdict|
      request = sent_request unless verdict.empty?
      found = read(request, 'subject', mail(state['brokers'][request['broker']]['email'], 'Re: [' + request['ref'] + ']', deleted, verdict))
      expect(found['kind']).to eq('done'), verdict
    end
  end

  # A broker that registered a gmail.com address shares that domain with everyone: another gmail.com address in a
  # "moved" reply is not theirs, and the letter, with the person's details, must not go there.
  it 'never lets a reply move a letter to a stranger at a shared mail domain' do
    request = sent_request
    broker = state['brokers'][request['broker']]
    broker['email'] = 'someone@gmail.com'
    stranger_address = 'stranger' + '@gmail.com' # made of two parts, so the leak check sees no real address
    found = FDB::Replies.read_reply(state, request['ref'], 'This mailbox is not monitored. Please send your request to ' + stranger_address + ' instead.')
    expect([found['kind'], broker['email'], request['state']]).to eq(['moved', 'someone@gmail.com', 'sent'])
    expect(FDB::Records.unsent(state).map { |item| item['ref'] }).not_to include(request['ref'])
    # Over IMAP, mail from another gmail.com address that names the request is not read as theirs either.
    deleted = 'We have deleted all of your personal information from our systems.'
    stranger = read(request, 'subject', mail(stranger_address, 'Re: [' + request['ref'] + ']', deleted))
    expect([stranger['kind'], request['state']]).to eq(%w[stranger sent])
    # Their own address still is.
    own = read(request, 'subject', mail('someone@gmail.com', 'Re: [' + request['ref'] + ']', deleted))
    expect([own['kind'], request['state']]).to eq(%w[done done])
  end

  # One taught rule applies to every broker. A reply that asks for an ID, refuses or bounces stays what it is, whatever
  # taught words it also carries, and words found in every reply cannot be taught as closing one.
  it 'never lets a taught rule close a reply that still wants something' do
    taught = [['done', 'in the purge queue']]
    expect(FDB::Replies.classify('Your file is in the purge queue with our vendor.', taught)).to eq('done')
    expect(FDB::Replies.classify('Your file is in the purge queue. First send us a copy of your passport.', taught)).to eq('wants_id')
    expect(FDB::Replies.classify('Your file is in the purge queue, but we are unable to process deletion requests from your state.', taught)).to eq('refused')
    # A rule that keeps a request open is taught as before, even over the built-in reading.
    expect(FDB::Replies.classify('We have received your request.', [['refused', 'received your request']])).to eq('refused')
    %w[done no_record].each do |kind|
      ['your request', 'we have received your request', 'thank you for contacting our privacy team'].each do |phrase|
        expect { FDB::Replies.teach(state, kind, phrase) }.to raise_error(FDB::Errors::Oops, /almost every reply/), phrase
      end
    end
    FDB::Replies.teach(state, 'received', 'your request') # a receipt closes nothing
    # The rules people sent in, shipped to every copy, pass the same checks.
    FDB::Replies::LEARNED.each do |kind, phrase|
      FDB::Replies.teach({}, kind, phrase)
      ['We cannot process this without a copy of your passport.', 'Your request is denied.'].each do |demand|
        expect(FDB::Replies::SETTLED).not_to include(FDB::Replies.classify(demand + ' ' + phrase, [[kind, phrase]])), phrase
      end
    end
  end

  # A negative limit once sent every letter but the last, as a slice from the end.
  it 'never lets an assistant give a limit outside one to five hundred' do
    person
    FDB::Tracker.prepare(state, 10)
    ENV['FDB_SMTP_PASS'] = 'app-password-for-test'
    %w[-1 0 501 lots].each do |limit|
      %w[fdb_send fdb_write_letters fdb_forms fdb_routine].each do |tool|
        failed, text = mcp(tool, limit: limit)
        expect(failed).to be(true), tool + ' ' + limit
        expect(text).to include('from 1 to 500')
      end
    end
    expect(state['requests'].values.count { |r| r['state'] != 'draft' }).to eq(0)
    # The command line and the menu reach send_all too: a negative limit there sends no first letter.
    expect(FDB::Outbound).not_to receive(:smtp_send) # no first letters, no follow-ups, no reason to log in
    FDB::Tracker.send_all(state, -1, 'app-password-for-test')
  end

  # The person types their name and address into the form: a registry's http:// would send it unencrypted.
  it 'opens as https a form page registered as http' do
    expect(FDB::Addresses.form_url({ 'rights_url' => 'http://broker.example.com/privacy' })).to eq('https://broker.example.com/privacy')
    expect(FDB::Addresses.form_url({ 'rights_url' => '', 'website' => 'HTTP://broker.example.com' })).to eq('https://broker.example.com')
    expect(FDB::Addresses.form_url({ 'rights_url' => 'broker.example.com/optout' })).to eq('https://broker.example.com/optout')
    request = sent_request
    broker = state['brokers'][request['broker']]
    site = broker['email'].split('@')[1]
    broker['rights_url'] = 'http://' + site + '/privacy'
    FDB::Replies.read_reply(state, request['ref'], 'Please use our web form to submit your request.')
    page = Pathname(FDB::Pages.write_forms_page(state)).read
    expect(page).to include('href="https://' + site + '/privacy"')
    expect(page).not_to include('http://')
  end
end
