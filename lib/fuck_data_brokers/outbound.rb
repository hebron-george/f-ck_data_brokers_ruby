# frozen_string_literal: true

require 'net/smtp'
require 'openssl'
require_relative 'addresses'
require_relative 'errors'
require_relative 'mailsettings'
require_relative 'mime'
require_relative 'storage'

module FuckDataBrokers
  # Sending through your own mailbox: drafts on disk, and SMTP with an app password or Bridge password.
  module Outbound
    SMTP_HELP = 'Sending from here uses your own free mailbox. Create an "app password" in your email account\'s security settings ' \
                '(the provider needs two-step sign-in turned on first), then run "send" and paste it when asked. It is saved only if you choose setup --mail smtp --remember. ' \
                'For a provider it does not know, "send" asks for the sending server too, with an optional :port (FDB_SMTP_HOST skips that question; add FDB_SMTP_PORT=465 if the server only takes encrypted connections there). No app password? Use the send page instead; it needs nothing.'

    # What a mail server said no with, as Python's smtplib names it.
    class SMTPError < StandardError; end

    # The server answered a command with an error code.
    class SMTPResponseError < SMTPError
      attr_reader :smtp_code, :smtp_error

      def initialize(code, text)
        @smtp_code, @smtp_error = code, text
        super('(' + code.to_s + ', ' + text.to_s.inspect + ')')
      end
    end

    class SMTPAuthenticationError < SMTPResponseError; end

    # The connection to the server closed before the mail was through.
    class SMTPServerDisconnected < SMTPError; end

    # The server refused every recipient of a message: {address => [code, text]}.
    class SMTPRecipientsRefused < SMTPError
      attr_reader :recipients

      def initialize(recipients)
        @recipients = recipients
        super(recipients.inspect)
      end
    end

    # The provider refused to send this email now; it says nothing about the broker's address.
    class SendingLimit < SMTPResponseError; end

    # One connection to the sending server, encrypted and checked before the password is given. The tests stand in
    # their own for it through Outbound.smtp_factory.
    class SMTPConnection
      def initialize(host, port, implicit:, context:, timeout: 60)
        @smtp = Net::SMTP.new(host, port)
        @smtp.open_timeout = @smtp.read_timeout = timeout
        implicit ? @smtp.enable_tls(context) : @smtp.enable_starttls(context)
        @smtp.start(helo: 'localhost') # your computer's name is never given; outlook.com also refuses some names
      rescue Net::SMTPError => e
        raise Outbound.converted(e)
      end

      def login(user, password)
        type = if @smtp.capable_plain_auth? then :plain
               elsif @smtp.capable_login_auth? then :login
               else :cram_md5
               end
        @smtp.authenticate(user, password, type)
      rescue Net::SMTPError => e
        raise Outbound.converted(e)
      end

      # Hand one message over. Returns the recipients the server refused while taking it for the rest.
      def send_message(message)
        recipients = [message['To'], message['Bcc']].compact.map { |value| Addresses.sender(value) }.reject(&:empty?)
        message.headers.reject! { |name, _| name.casecmp?('Bcc') }
        @smtp.mailfrom(Addresses.sender(message['From']))
        refused = {}
        recipients.each do |address|
          @smtp.rcptto(address)
        rescue Net::SMTPFatalError, Net::SMTPServerBusy => e
          refused[address] = [e.response.status.to_i, e.response.string.sub(/\A\d{3}[ -]/, '').strip]
        end
        if refused.size == recipients.size
          @smtp.rset
          raise SMTPRecipientsRefused, refused
        end
        @smtp.data(message.to_s("\r\n"))
        refused
      rescue Net::SMTPError => e
        raise Outbound.converted(e)
      end

      def close
        @smtp.finish if @smtp.started?
      rescue StandardError
        nil
      end
    end

    class << self
      # What opens the connection to the sending server. The tests put a stand-in here.
      attr_accessor :smtp_factory, :pause
    end
    self.smtp_factory = ->(host, port, implicit:, context:) { SMTPConnection.new(host, port, implicit: implicit, context: context) }
    self.pause = ->(seconds) { sleep seconds }

    module_function

    def converted(problem)
      code = problem.respond_to?(:response) && problem.response ? problem.response.status.to_i : 0
      text = problem.respond_to?(:response) && problem.response ? problem.response.string.sub(/\A\d{3}[ -]/, '').strip : problem.message
      problem.is_a?(Net::SMTPAuthenticationError) ? SMTPAuthenticationError.new(code, text) : SMTPResponseError.new(code, text)
    end

    def smtp_host(profile)
      MailSettings.endpoint(profile, 'SMTP')['host']
    end

    # Your own provider refusing to send more is not a dead broker address (issue 139). Posteo answers a new account's 51st
    # email in an hour with "521 Spamschutz: Der Versand ist auf 50 E-Mails pro Stunde begrenzt" at the recipient, the same
    # step at which a server says an address does not exist. A temporary refusal (4xx) or one that speaks of a limit stops the
    # run with nothing marked; what went out before it is recorded, and the rest go on the next run.
    LIMIT_WORDS = /limit|begrenzt|quota|\brate\b|too many|exceed|try again later|temporar|throttl/i

    def sending_limit(answer)
      code, text = answer.is_a?(Array) && answer.size == 2 ? answer : [0, '']
      (400...500).cover?(code.to_i) || Util.text(text).match?(LIMIT_WORDS)
    end

    # Whether an error from the mail server is the provider's sending limit.
    def limited(problem)
      if problem.is_a?(SMTPRecipientsRefused)
        return !problem.recipients.empty? && problem.recipients.values.all? { |answer| sending_limit(answer) }
      end

      problem.is_a?(SMTPResponseError) && sending_limit([problem.smtp_code, problem.smtp_error])
    end

    # Outlook.com, Hotmail and Live take only Microsoft's own sign-in (Modern Auth, OAuth2), never a password or an app
    # password: https://support.microsoft.com/office/d088b986-291d-42b8-9564-9c414e2aa040 (issue 52). Say so before
    # asking for a password the mailbox refuses whatever it is.
    def check_sign_in(profile)
      return unless smtp_host(profile) == MailSettings::FREE_MAIL['outlook.com']

      raise Errors::Oops, 'Outlook.com, Hotmail and Live mailboxes take only Microsoft\'s own sign-in, not a password or app password, ' \
                          'so use setup --mail graph for Microsoft sign-in or use the send page.'
    end

    def make_email(profile, to, subject, body, cte = nil)
      Mime.build(from: profile['email'], to: to, subject: subject, body: body, cte: cte)
    end

    def write_draft(profile, to, subject, body, ref, label)
      # A draft is written as plain text, with none of the quoted-printable "=" line breaks that some mail programs
      # misread, showing "eras=re" for "erasure" (issue 53). Mail the tool sends itself is still encoded for the wire.
      path = Storage.outbox(ref + '-' + label + '.eml')
      Storage.private_output(path) { |draft| draft.write(make_email(profile, to, subject, body, '8bit').to_bytes) }
      path.to_s
    end

    def ready_message(profile, item, copy: false)
      message = make_email(profile.merge('email' => Util.pick(item['sender'], profile['email'])), item['to'], item['subject'], item['body'])
      message['Bcc'] = profile['email'] if copy && message['From'] != profile['email'] # SMTP does not file a copy in Sent
      message['Date'] = Mime.date
      message['Message-ID'] = Mime.message_id(message['From'].rpartition('@')[2])
      message
    end

    def api_send(client, profile, items, sent)
      items.each_with_index do |item, number|
        pause.call(2) if number.positive?
        message = ready_message(profile, item)
        client.send_message(message)
        sent.call(item.merge('message_id' => message['Message-ID']))
      end
    end

    # Send through your own mailbox. A password is saved only on explicit request in setup.
    # The connection is encrypted and the server's identity is checked before the password is given.
    # `sent` is called after each email the server accepts, so a failure half way never causes a second copy,
    # and with bounced: true for one whose address the server says does not exist; the rest still go.
    def smtp_send(profile, items, password = nil, sent = ->(_item, bounced: false) {})
      if Util.blank?(smtp_host(profile))
        raise Errors::Oops, 'This tool does not know the sending server for ' + Util.pick(Addresses.email_domain(profile['email']), 'your address') + '. Your provider\'s help pages list it (search its name and "SMTP server"). ' \
                            'Type it when "send" asks, or set FDB_SMTP_HOST to it. No server or app password? Use the send page instead; it needs nothing.'
      end
      check_sign_in(profile)
      options = MailSettings.endpoint(profile, 'SMTP')
      context = MailSettings.context(options)
      password = MailSettings.password(profile, 'SMTP', options) if Util.blank?(password)
      server = smtp_factory.call(options['host'], options['port'], implicit: options['implicit'], context: context)
      begin
        server.login(options['user'], password)
        items.each_with_index do |item, number|
          pause.call(2) if number.positive? # no need to look like the spammers we are writing to
          message = ready_message(profile, item, copy: true)
          refused = begin
            server.send_message(message) || {} # with a Bcc, a dead broker address no longer refuses the whole message
          rescue SMTPRecipientsRefused => e
            e.recipients.empty? ? { item['to'] => nil } : e.recipients
          end
          if refused.key?(item['to'])
            if sending_limit(refused[item['to']])
              code, text = refused[item['to']]
              raise SendingLimit.new(code, text)
            end
            sent.call(item, bounced: true)
          else
            sent.call(item.merge('message_id' => message['Message-ID'])) # a true bounce carries this ID back; see Inbound.believed_bounce
          end
        end
      ensure
        server.close
      end
    end

    def certificate_problem?(problem)
      problem.is_a?(OpenSSL::SSL::SSLError) && problem.message.match?(/certificate verify failed|does not match|hostname/i)
    end

    def explain(problem)
      return MailSettings::CERT_HELP if certificate_problem?(problem)
      if problem.is_a?(SMTPAuthenticationError)
        return 'Your email provider refused that password. It wants an app password, not your normal one. ' + SMTP_HELP
      end

      if limited(problem)
        said = problem.is_a?(SMTPResponseError) ? problem.smtp_error : problem.recipients.values.first[1]
        said = Util.squash(Util.text(said))[0, 300]
        return 'Your email provider stopped sending: it limits how many emails you may send, and said "' + said + '". That email did not go out, ' \
               'and nothing after it was tried. A new account is often held to a few dozen an hour and a few hundred a day for its first week. ' \
               'Wait an hour, or until tomorrow if it speaks of a day, before sending more.'
      end
      'That did not work: ' + problem.message
    end
  end
end
