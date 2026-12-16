# frozen_string_literal: true

require 'digest'
require 'net/imap'
require 'openssl'
require 'set'
require 'time'
require_relative 'addresses'
require_relative 'clock'
require_relative 'errors'
require_relative 'html'
require_relative 'mailsettings'
require_relative 'mime'
require_relative 'outbound'
require_relative 'person'
require_relative 'replies'

module FuckDataBrokers
  # Reading replies straight from your own mailbox, read-only, with the same app password as sending.
  module Inbound
    MAILBOX_WAIT = 120 # seconds of silence from the mail server before the run gives up

    # A mailbox that said no: a refused login, a folder it does not have, a command it would not take.
    class MailboxError < StandardError; end

    # One connection to your mailbox, opened read-only folder by folder. The tests stand in their own for it through
    # Inbound.imap_factory, with the same five methods.
    class IMAPBox
      def initialize(host, port, implicit:, context:)
        params = { verify_mode: OpenSSL::SSL::VERIFY_PEER, cert_store: context.cert_store }
        @imap = Net::IMAP.new(host, port: port, ssl: implicit ? params : false, open_timeout: MAILBOX_WAIT)
        return if implicit

        begin
          @imap.starttls(params)
        rescue Net::IMAP::ResponseError
          @imap.disconnect
          raise Errors::Oops, 'The mailbox refused STARTTLS. No password was sent.'
        rescue StandardError
          @imap.disconnect
          raise
        end
      rescue Net::IMAP::ResponseError => e
        raise MailboxError, e.message
      end

      def login(user, password)
        @imap.login(user, password)
      rescue Net::IMAP::ResponseError => e
        raise MailboxError, e.message
      end

      # Open a folder without changing anything in it. False when the server has no such folder.
      def select_readonly(folder)
        @imap.examine(Inbound.utf7_folder(folder))
        true
      rescue Net::IMAP::NoResponseError
        false
      end

      def search_since(day)
        @imap.search(['SINCE', day])
      rescue Net::IMAP::ResponseError => e
        raise MailboxError, e.message
      end

      # [number, the From, Subject and Message-ID lines, when it arrived] for each message.
      def fetch_headers(numbers)
        field = 'BODY[HEADER.FIELDS (FROM SUBJECT MESSAGE-ID)]'
        (@imap.fetch(numbers, ['INTERNALDATE', 'BODY.PEEK[HEADER.FIELDS (FROM SUBJECT MESSAGE-ID)]']) || []).map do |data|
          arrived = begin
            Time.strptime(data.attr['INTERNALDATE'].to_s, '%d-%b-%Y %H:%M:%S %z').to_i
          rescue ArgumentError
            nil
          end
          [data.seqno, data.attr[field] || data.attr.find { |key, _| key.start_with?('BODY[HEADER') }&.last || '', arrived]
        end
      rescue Net::IMAP::ResponseError => e
        raise MailboxError, e.message
      end

      def fetch_message(number)
        (@imap.fetch(number, 'BODY.PEEK[]') || []).first&.attr&.fetch('BODY[]', nil)
      rescue Net::IMAP::ResponseError => e
        raise MailboxError, e.message
      end

      def logout
        @imap.logout
        @imap.disconnect
      rescue StandardError
        nil
      end
    end

    class << self
      # What opens the connection to your mailbox. The tests put a stand-in here.
      attr_accessor :imap_factory
    end
    self.imap_factory = ->(host, port, implicit:, context:) { IMAPBox.new(host, port, implicit: implicit, context: context) }

    module_function

    def reading_server(sending)
      MailSettings.reading_server(sending)
    end

    # The reading server is the sending server's twin: smtp.example.com, imap.example.com.
    def imap_host(profile)
      Outbound.check_sign_in(profile)
      host = MailSettings.endpoint(profile, 'IMAP')['host']
      raise Errors::Oops, 'I do not know your provider\'s mail server. Set FDB_IMAP_HOST, or paste replies with "reply".' if Util.blank?(host)

      host
    end

    # The connection to your mailbox, encrypted from the first byte or upgraded with STARTTLS before any password is
    # sent. One run works at a time, so a server that never answers must not hold up every run after it: the
    # connection gives up after MAILBOX_WAIT seconds.
    def reach(connect, host, options = nil)
      options ||= { 'port' => 993, 'implicit' => true }
      context = MailSettings.context(options)
      (connect || imap_factory).call(host, options['port'], implicit: options['implicit'], context: context)
    end

    MONTHS = %w[Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec].freeze

    # The day before a moment, as a mail server's search wants it, such as 28-Nov-2026, whatever language the computer
    # speaks. A server searches by its own date for a message, in its own timezone (RFC 3501, 6.4.4), so a bounce that came
    # minutes after an evening letter can carry an earlier date than the letter's. Starting a day early misses nothing.
    def imap_day(stamp)
      moment = Time.at(stamp - Clock::DAY).utc
      format('%02d-%s-%d', moment.day, MONTHS[moment.month - 1], moment.year)
    end

    # Mail domains anyone can sign up at: a reply from one says nothing about which broker sent it.
    SHARED_MAIL = %w[gmail.com googlemail.com yahoo.com outlook.com hotmail.com live.com icloud.com me.com aol.com proton.me protonmail.com gmx.com gmx.net mail.com zoho.com yandex.com].freeze
    CLOSED = %w[done no_record refused bounced].freeze
    # Providers whose bounces come from a sister domain: Gmail's come from googlemail.com.
    SISTER_DOMAINS = [%w[gmail.com googlemail.com], %w[icloud.com me.com mac.com]].freeze
    DAEMONS = %w[mailer-daemon postmaster].freeze

    def under(domain, base)
      Util.present?(domain) && Util.present?(base) && (domain == base || domain.end_with?('.' + base))
    end

    # The domains your own mail provider writes from: your addresses', your sending and reading servers' (mail.example.org
    # is example.org's), and their sister domains.
    def provider_domains(profile)
      found = Person.own_emails(profile).map { |address| Addresses.email_domain(address) }
      [Outbound.smtp_host(profile), MailSettings.endpoint(profile, 'IMAP')['host']].each do |host|
        labels = host.to_s.strip.gsub(/\A\.+|\.+\z/, '').downcase.split('.', -1)
        found << (labels.size >= 3 ? labels[1..] : labels).join('.') if labels.size >= 2
      end
      SISTER_DOMAINS.each { |group| found |= group if (found & group).any? }
      found.uniq.reject(&:empty?)
    end

    # Whether a mail quotes the ID one of the request's letters went out with.
    def carries_sent_id(request, full)
      (request['sent_ids'] || []).any? { |ident| !ident.gsub(/\A[<> ]+|[<> ]+\z/, '').empty? && full.include?(ident.gsub(/\A[<> ]+|[<> ]+\z/, '').downcase) }
    end

    # Whether your mail provider found that a mail does not come from the domain it names. A provider writes what its
    # checks found (SPF, DKIM, DMARC) at the top of each mail it takes in; only that top line is its own, a sender can add
    # lines below it. No such line, or one that fails nothing, leaves the mail as it was read before.
    def fails_sender_checks(message)
      lines = message.get_all('Authentication-Results')
      top = lines.empty? ? '' : Util.squash(lines[0].to_s.downcase)
      top.match?(/\bdmarc=fail\b/) || (top.match?(/\bspf=(?:fail|softfail)\b/) && !top.match?(/\bdkim=pass\b/))
    end

    # Whether a bounce can be acted on. Anyone can write "mailer-daemon" in front of their own domain, so that alone
    # proves nothing. It is believed when it carries the ID one of the request's letters went out with, which only your
    # provider, the broker's mail server and the broker ever saw; or when it comes from your own provider's mail server,
    # or from the broker's own domain. A letter sent from your mail app has no ID on record, so those two still count.
    def believed_bounce(profile, request, broker, sender, full, forged = false)
      return true if carries_sent_id(request, full)
      return false if forged # the name in front of it is all the other two go by

      domain, home = Addresses.plain_domain(sender), Addresses.email_domain(broker['email'])
      return true if DAEMONS.include?(sender.split('@').first.to_s) && provider_domains(profile).any? { |own| under(domain, own) }

      !SHARED_MAIL.include?(home) && under(domain, home)
    end

    # One message the reader cannot take apart, such as one in a character set nobody knows. It is listed once, and
    # the rest are still read: one odd message, or one made to trip the reader, must not stop every run after it.
    def unreadable(state, sent, seen, ref, raw, problem)
      ident = begin
        (Mime.parse(raw)['Message-ID'] || '').strip
      rescue StandardError
        ''
      end
      ident = 'sha256:' + Digest::SHA256.hexdigest(raw.to_s.b) if ident.empty?
      ref = Util.pick(ref, Util.text(raw).downcase.scan(/req-[0-9a-f]{8}/).find { |r| sent.key?(r) } || '')
      return nil if seen.include?(ident)

      seen << ident
      return nil if Util.blank?(ref)

      { 'ref' => ref, 'broker' => state['brokers'][sent[ref]['broker']]['name'], 'kind' => 'unreadable', 'answer' => nil,
        'meaning' => 'Mail about this request came in that I could not read to the end (' + (problem.message.empty? ? problem.class.name : problem.message)[0, 120] + '), ' \
                     'so check it yourself: open it in your mail app, and if it answers your request, paste it with "reply".' }
    end

    # Mail you sent: from one of your addresses, or your own copy of a letter sent from a per-broker address.
    def yours(profile, mine, sender)
      mine.include?(sender) || (Util.present?(profile['alias_domain']) && sender.end_with?('@' + profile['alias_domain']))
    end

    # What one downloaded message means for your requests: an item to list, or nil for mail that is not about them.
    def read_message(state, profile, sent, mine, seen, ref, how, raw, fallback = nil)
      message = Mime.parse(raw)
      sender, part = Addresses.sender(message['From']), message.body_part(%w[plain html])
      body = part ? part.content : ''
      stable = [message['From'], message['Date'], message['Subject'], body].map(&:to_s).join("\0")
      ident = (message['Message-ID'] || '').strip
      ident = 'sha256:' + Digest::SHA256.hexdigest(stable.delete("\0").empty? ? raw.to_s.b : stable.b) if ident.empty?
      texts = message.walk.select { |piece| piece.maintype == 'text' }.map { |piece| piece.content.to_s }
      full = (Util.text(raw) + texts.join(' ')).downcase # decoded, so no line break splits an address
      bounce = how == 'bounce' || DAEMONS.include?(sender.split('@').first.to_s) || message.walk.any? { |piece| piece.content_type == 'message/delivery-status' }
      if ref.nil? # a bounce carries a copy of the letter's headers, and so its reference, in a part of its own
        ref = full.scan(/req-[0-9a-f]{8}/).find { |r| sent.key?(r) } || ''
        ref, how = fallback, 'domain' if ref.empty? && fallback
      end
      return nil if seen.include?(ident) || yours(profile, mine, sender)

      seen << ident # downloaded once, read once: a bounce of other mail, or of an old address, is not fetched again
      return nil if Util.blank?(ref)

      broker = state['brokers'][sent[ref]['broker']]
      # A bounce counts only if it names the address the letter goes to now, wherever it was found: a letter sent
      # again to a corrected address has not bounced. A server still trying ("Action: delayed") has not given up.
      return nil if bounce && !full.include?(Util.pick(broker['email'], "\0").downcase)

      shown = part && part.subtype == 'html' ? Html.unescape(body.gsub(/<[^<>]+>/, ' ')) : body
      text = message['Subject'].to_s + "\n" + shown[0, Replies::READ_LIMIT]
      subject = Addresses.printable(message['Subject'].to_s)[0, 200]
      actions = full.scan(/^action:\s*([a-z]+)/).flatten
      if bounce && actions.any? && !actions.include?('failed')
        return { 'ref' => ref, 'broker' => broker['name'], 'kind' => 'delayed', 'answer' => nil,
                 'meaning' => 'Your mail server has not delivered the letter yet and is still trying. Nothing changed; if it gives up, that bounce will be read.' }
      end
      forged = fails_sender_checks(message)
      who = Util.pick(sender, 'an unknown address')
      if bounce && !believed_bounce(profile, sent[ref], broker, sender, full, forged)
        return { 'ref' => ref, 'broker' => broker['name'], 'kind' => 'unconfirmed', 'reads_as' => Replies.classify(text), 'subject' => subject, 'answer' => nil,
                 'meaning' => 'This says your letter bounced, but it came from ' + who + ', which is neither your own mail provider nor the broker, ' \
                              'and it does not carry the ID your letter went out with. Anyone can put "mailer-daemon" in front of their own domain, so I changed nothing. ' \
                              'If your letter really did not arrive, paste this with "reply".' }
      end
      if how == 'domain' && !full.include?(ref) && !(bounce && carries_sent_id(sent[ref], full))
        return { 'ref' => ref, 'broker' => broker['name'], 'kind' => 'unconfirmed', 'reads_as' => Replies.classify(text), 'subject' => subject, 'answer' => nil,
                 'meaning' => 'Mail came from ' + sender + ', the broker\'s own domain, but it does not name your request, so I changed nothing: it could be about something else, such as an account you hold with them. Read it yourself; if it answers your request, paste it with "reply".' }
      end
      if forged && !bounce
        return { 'ref' => ref, 'broker' => broker['name'], 'kind' => 'unconfirmed', 'reads_as' => Replies.classify(text), 'subject' => subject, 'answer' => nil,
                 'meaning' => 'Mail that says it is from ' + who + ' did not pass your mail provider\'s checks that it really comes from that domain, so I changed nothing. ' \
                              'Read it yourself; if you are sure it is theirs, paste it with "reply".' }
      end
      reads = bounce ? Replies.classify(text, state['learned'] || []) : ''
      if bounce && reads != 'bounced'
        # A bounce says one thing: the letter did not arrive. Mail dressed as one (a "mailer-daemon" name, a delivery-report
        # part) skips the checks a reply must pass, so whatever else it says (deleted, use our form, write to another
        # address) is not acted on.
        return { 'ref' => ref, 'broker' => broker['name'], 'kind' => 'unconfirmed', 'reads_as' => reads, 'subject' => subject, 'answer' => nil,
                 'meaning' => 'Mail from ' + who + ' looks like a delivery report, but it does not plainly say your letter could not be delivered, so I changed nothing. ' \
                              'Read it yourself; if it answers your request, paste it with "reply".' }
      end
      # From the broker's own domain, or, where that domain is one anyone can sign up at, from the broker's own address only.
      home = Addresses.email_domain(broker['email'])
      theirs = sender == (broker['email'] || '').downcase || (!SHARED_MAIL.include?(home) && Addresses.plain_domain(sender) == home)
      return Replies.read_reply(state, ref, text) if bounce || (Util.present?(Addresses.plain_domain(sender)) && theirs)

      { 'ref' => ref, 'broker' => broker['name'], 'kind' => 'stranger', 'answer' => nil,
        'meaning' => 'A reply came from ' + who + ', which is not the broker\'s own address, so I changed nothing. Read it yourself; if it is theirs, paste it with "reply".' }
    end

    MISSING_FOLDERS = 'Not read, because your mailbox has no folder by this name (check FDB_IMAP_FOLDERS): '

    # The folders to read, from FDB_IMAP_FOLDERS (comma separated), INBOX when it is not set. A mail rule can file
    # the brokers' replies into a folder of their own, where a look at INBOX alone never finds them.
    def mail_folders
      ENV.fetch('FDB_IMAP_FOLDERS', 'INBOX').split(',').map(&:strip).reject(&:empty?)
    end

    # The folder name in modified UTF-7 (RFC 3501, 5.1.3). Plain ASCII stays as written, "&" becomes "&-", and every
    # other run of letters goes into modified UTF-7, so "Données" becomes "Donn&AOk-es".
    def utf7_folder(name)
      out, run = +'', +''
      close_run = lambda do
        unless run.empty?
          out << '&' + [run.encode('UTF-16BE')].pack('m0').delete('=').tr('/', ',') + '-'
          run = +''
        end
      end
      name.each_char do |letter|
        if letter.between?(' ', '~')
          close_run.call
          out << (letter == '&' ? '&-' : letter)
        else
          run << letter
        end
      end
      close_run.call
      out
    end

    # The folder name in the form IMAP takes on the wire: modified UTF-7, quoted when it has a space, a quote or a backslash.
    def imap_folder(name)
      wire = utf7_folder(name)
      wire.match?(/[ "\\]/) ? '"' + wire.gsub(/[\\"]/) { |char| '\\' + char } + '"' : wire
    end

    # Read the brokers' replies straight from your own mailbox, the way a mail app does: this computer to your
    # provider, nobody in between. It only looks, it changes nothing there, and it asks only for mail about your requests:
    # mail whose subject carries one of your references, bounces, whose copy of your letter carries one, and mail from the
    # domain of a broker with an open request, when no other open request shares that domain, since many brokers write
    # back without the reference; all of it from the day the letter went out. It asks the server once for the list and
    # once for the senders and subjects, and downloads only the messages it reads. A reply is acted on only when it comes from the broker's
    # own mail domain and names the request, or is a bounce that names the address the letter goes to now and says the
    # letter failed. Mail from the broker's domain that does not name the request, such as a receipt from a company you
    # are also a customer of, is listed for you to read and changes nothing.
    def inbox(state, password = nil, connect: nil, missing: nil, interactive: false)
      profile, out, seen = Person.need_profile(state), [], Set.new(state['read'] || [])
      mine = Person.own_emails(profile).map(&:downcase)
      sent = state['requests'].select { |_, r| Util.present?(r['sent_at']) && r['state'] != 'draft' }
      domains = {}
      own_domains = mine.map { |a| a.split('@').last }
      sent.each do |ref, request|
        domain = Addresses.email_domain(state['brokers'][request['broker']]['email'])
        (domains[domain] ||= []) << ref if Util.present?(domain) && !CLOSED.include?(request['state']) && !SHARED_MAIL.include?(domain) && !own_domains.include?(domain)
      end

      match_header = lambda do |sender, subject, ident, arrived|
        sender = Addresses.sender(sender)
        return nil if seen.include?(ident.to_s.strip) || yours(profile, mine, sender)

        ref = subject.to_s.downcase.scan(/req-[0-9a-f]{8}/).find { |r| sent.key?(r) }
        return [ref, 'subject', nil] if ref

        refs = (domains[Addresses.plain_domain(sender)] || []).select { |r| Util.blank?(arrived) || arrived >= sent[r]['sent_at'] - Clock::DAY }
        return [nil, 'bounce', refs.size == 1 ? refs[0] : nil] if DAEMONS.include?(sender.split('@').first.to_s)

        refs.size == 1 ? [refs[0], 'domain', nil] : nil
      end

      consume = lambda do |pick, raw|
        ref, how, fallback = pick
        found = begin
          read_message(state, profile, sent, mine, seen, ref, how, raw, fallback)
        rescue StandardError => e # one odd message never stops the rest, nor every run after it
          unreadable(state, sent, seen, ref, raw, e)
        end
        out << found if found
      end

      first = sent.values.map { |r| r['sent_at'] }.min || 0
      settings = MailSettings.load(profile)
      begin
        if CloudMail::PROVIDERS.key?(settings['transport'])
          if sent.any?
            client = CloudMail.connect(settings, interactive: interactive)
            client.messages(first - Clock::DAY).each do |sender, subject, ident, arrived, download|
              pick = match_header.call(sender, subject, ident, arrived)
              consume.call(pick, download.call) if pick
            end
          end
          return out
        end
        host = imap_host(profile)
        options = MailSettings.endpoint(profile, 'IMAP')
        password = MailSettings.password(profile, 'IMAP', options) if Util.blank?(password)
        box = reach(connect, host, options)
        begin
          box.login(options['user'], password)
          mail_folders.each do |folder|
            # A folder the server does not have answers NO and is passed over.
            unless box.select_readonly(folder)
              missing << folder if missing # a typo in FDB_IMAP_FOLDERS would otherwise read nothing without a word
              next
            end
            # One search for everything since the first letter went out, and three header lines of each; the matching is
            # done here. Two requests to the server however many letters are out, and a message read before is not
            # downloaded again. Nothing that came before a letter is an answer to it.
            numbers = sent.any? ? box.search_since(imap_day(first)) : []
            wanted = []
            numbers.each_slice(500) do |chunk|
              box.fetch_headers(chunk).each do |number, header, arrived|
                pick = begin # header lines no parser takes are passed over, and the rest still looked at
                  head = Mime.parse(header.to_s + "\r\n")
                  match_header.call(head['From'], head['Subject'], head['Message-ID'], arrived)
                rescue StandardError
                  next
                end
                wanted << [pick, number] if pick
              end
            end
            wanted.each do |pick, number|
              raw = box.fetch_message(number)
              consume.call(pick, raw) unless raw.nil?
            end
          end
        ensure
          box.logout
        end
      rescue OpenSSL::SSL::SSLError => e
        raise Errors::Oops, MailSettings::CERT_HELP if Outbound.certificate_problem?(e)

        raise
      rescue MailboxError => e
        raise Errors::Oops, 'Your mailbox said no (' + e.message[0, 120] + '). It wants an app password, and mail-app access (IMAP) switched on in your email settings.'
      ensure # mail already acted on stays recorded when a run stops partway; read again, a refusal would count twice
        state['read'] = seen.to_a.sort
      end
      out
    end
  end
end
