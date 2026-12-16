# frozen_string_literal: true

require 'ipaddr'
require 'json'
require 'openssl'
require_relative 'addresses'
require_relative 'errors'
require_relative 'prompts'
require_relative 'storage'
require_relative 'vault'

module FuckDataBrokers
  # Mail settings belong to a single profile. Only the person at the CLI can configure them.
  module MailSettings
    FREE_MAIL = { 'gmail.com' => 'smtp.gmail.com', 'googlemail.com' => 'smtp.gmail.com', 'outlook.com' => 'smtp-mail.outlook.com',
                  'hotmail.com' => 'smtp-mail.outlook.com', 'live.com' => 'smtp-mail.outlook.com', 'yahoo.com' => 'smtp.mail.yahoo.com',
                  'icloud.com' => 'smtp.mail.me.com', 'me.com' => 'smtp.mail.me.com' }.freeze
    CERT_HELP = 'Could not verify the mail server certificate. Check the server name and certificate. For Proton Mail Bridge, ' \
                'export its TLS certificate and set FDB_MAIL_CA_FILE to the certificate file, or choose it in setup --mail bridge. ' \
                'Keep the private key private.'

    module_function

    def load(profile = nil)
      path = Storage.record_file('mail.json')
      return {} unless path.exist?

      begin
        saved = JSON.parse(File.read(path, encoding: 'UTF-8'))
        raise ArgumentError unless saved.is_a?(Hash) && saved['email'].is_a?(String) && !saved['email'].empty?

        transport = saved['transport']
        raise ArgumentError unless %w[smtp graph gmail].include?(transport) && [true, false].include?(saved.fetch('remember', false))

        if transport == 'smtp'
          %w[SMTP IMAP].each do |protocol|
            config = saved.fetch(protocol, {})
            raise ArgumentError unless config.is_a?(Hash) && config.values.all?(String)
          end
          raise ArgumentError unless saved.fetch('ca', '').is_a?(String)
        else
          (transport == 'graph' ? %w[client_id tenant] : %w[client_id]).each do |key|
            raise ArgumentError unless saved[key].is_a?(String) && !saved[key].empty?
          end
        end
      rescue JSON::ParserError, ArgumentError, EncodingError, SystemStackError, JSON::NestingError
        raise Errors::Oops, 'The saved mail settings are unreadable. Check mail.json before continuing.'
      end
      if profile && saved['email'].downcase != profile['email'].downcase
        raise Errors::Oops, 'The saved mail settings belong to another address. Run setup --mail clear or configure this mailbox.'
      end

      saved
    end

    def save(settings, credential = nil)
      old = load
      path = Storage.record_file('mail.json')
      if settings.empty?
        Vault.access(old, 'clear') if old['remember'] # keep the entry's lookup details until the keychain confirms removal
        FileUtils.rm_f(path)
        return
      end
      settings = settings.merge('remember' => true) if credential
      Storage.private_output(path) do |out|
        out.write(JSON.pretty_generate(settings, indent: '  '))
        Vault.access(settings, 'save', credential) if credential
        if old['remember'] && old != settings
          begin
            Vault.access(old, 'clear')
          rescue Errors::Oops
            Vault.access(settings, 'clear') if credential
            raise
          end
        end
      end
    end

    # Accept a DNS name or IP address, optionally with a port. Brackets disambiguate IPv6.
    def server(value, protocol)
      value = value.strip
      return ['', ''] if value.empty?

      if value.start_with?('[') && (found = value.match(/\A\[([0-9a-fA-F:.]+)\](?::([0-9]+))?\z/))
        begin
          address = IPAddr.new(found[1])
          return [address.to_s, found[2] || ''] if address.ipv6?
        rescue IPAddr::Error
          nil
        end
      end
      host, sep, port = value.partition(':')
      if !host.match?(/\A[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*\z/) || (!sep.empty? && port.empty?)
        raise Errors::Oops, 'Enter the ' + protocol + ' server name or host:port, with no URL, username or password.'
      end

      [host.downcase, port]
    end

    def reading_server(sending)
      # Only replace a first label of smtp. mail.smtp2go.com must never become mail.imap2go.com.
      sending.sub(/\Asmtp(?=[.-])/i, 'imap')
    end

    def endpoint(profile, protocol, settings = nil, env = nil)
      saved = settings.nil? ? load(profile) : settings
      env = ENV.to_h if env.nil?
      prefix = 'FDB_' + protocol + '_'
      config = saved.fetch(protocol, {})
      raw = Util.pick(env[prefix + 'HOST'], config['server'])
      if Util.blank?(raw) && protocol == 'IMAP'
        host, inline = reading_server(endpoint(profile, 'SMTP', saved, env)['host']), ''
      else
        host, inline = server(Util.pick(raw, FREE_MAIL.fetch(Addresses.email_domain(profile['email']), '')).to_s, protocol)
      end
      mode = Util.pick(env[prefix + 'SECURITY'], config['security'], '').downcase
      mode = 'ssl' if env[prefix + 'SSL'] == '1'
      raise Errors::Oops, prefix + 'SECURITY must be ssl or starttls. Unencrypted mail is not supported.' unless ['', 'ssl', 'starttls'].include?(mode)

      default = protocol == 'SMTP' ? (mode == 'ssl' ? '465' : '587') : (mode == 'starttls' ? '143' : '993')
      port = Util.pick(env[prefix + 'PORT'], inline, default)
      raise Errors::Oops, prefix + 'PORT must be a port number between 1 and 65535.' unless port.match?(/\A[0-9]{1,5}\z/) && (1..65_535).cover?(port.to_i)

      user = Util.pick(env[prefix + 'USER'], config['user'], env['FDB_SMTP_USER'], profile['email'])
      { 'host' => host, 'port' => port.to_i, 'user' => user, 'ca' => Util.pick(env['FDB_MAIL_CA_FILE'], saved['ca']).then { |ca| Util.present?(ca) ? ca : nil },
        'implicit' => mode.empty? ? protocol == 'IMAP' || port.to_i == 465 : mode == 'ssl' }
    end

    def context(options)
      tls = OpenSSL::SSL::SSLContext.new
      store = OpenSSL::X509::Store.new
      store.set_default_paths
      if Util.present?(options['ca'])
        begin
          store.add_file(options['ca'])
        rescue OpenSSL::X509::StoreError, SystemCallError, IOError
          raise Errors::Oops, CERT_HELP
        end
      end
      tls.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER, cert_store: store)
      tls
    end

    def password(profile, protocol, options = nil)
      configured = Util.pick(ENV['FDB_' + protocol + '_PASS'], ENV['FDB_SMTP_PASS'])
      return configured if Util.present?(configured)

      saved = load(profile)
      return '' unless saved['remember']
      if (options || endpoint(profile, protocol, saved)) != endpoint(profile, protocol, saved, {})
        raise Errors::Oops, 'Mail settings changed. Supply a password for this connection or run setup --mail again.'
      end

      begin
        value = JSON.parse(Vault.access(saved).to_s).fetch(protocol)
        raise ArgumentError unless value.is_a?(String) && !value.empty?

        value
      rescue JSON::ParserError, ArgumentError, KeyError, TypeError, NoMethodError
        raise Errors::Oops, 'The saved mail password is missing or unreadable. Run setup --mail again.'
      end
    end

    def configure(profile, transport, remember)
      if transport == 'clear'
        save({})
        puts 'Cleared the saved mail settings.'
        return
      end
      bridge = transport == 'bridge'
      puts 'Use the servers, ports, username and password shown by Proton Mail Bridge.' if bridge
      settings = { 'email' => profile['email'], 'transport' => 'smtp' }
      smtp = bridge ? '127.0.0.1:1025' : FREE_MAIL.fetch(Addresses.email_domain(profile['email']), '')
      %w[SMTP IMAP].each do |protocol|
        if protocol == 'SMTP'
          default = smtp
        else
          paired = reading_server(server(settings['SMTP']['server'], 'SMTP')[0])
          default = bridge ? '127.0.0.1:1143' : paired.include?(':') ? '[' + paired + ']' : paired
        end
        host = Prompts.ask(protocol + ' server (host:port)', default)
        raise Errors::Oops, 'Enter a server for ' + protocol + '.' if host.empty?

        mode = (protocol == 'SMTP' && !host.end_with?(':465')) || (bridge && protocol == 'IMAP') ? 'starttls' : 'ssl'
        security = Prompts.ask(protocol + ' security (starttls or ssl)', mode).downcase
        user = Prompts.ask(protocol + ' username', settings.fetch('SMTP', {}).fetch('user', profile['email']))
        settings[protocol] = { 'server' => host, 'security' => security, 'user' => user }
        endpoint(profile, protocol, settings, {})
      end
      ca = Prompts.ask('Optional trusted TLS certificate file (PEM, Enter for system trust)')
      unless ca.empty?
        # Only accept a regular certificate file chosen here by the local operator.
        # Reject network shares before Windows attempts to authenticate to them.
        path = File.expand_path(ca)
        home = Storage.real_path(File.expand_path('~'))
        help_text = 'Choose a local PEM file inside your home directory or leave the field empty for system trust. ' \
                    'To use a certificate elsewhere, set FDB_MAIL_CA_FILE.'
        raise Errors::Oops, help_text if ca.start_with?('\\\\', '//') || path.start_with?('\\\\', '//')

        path = Storage.real_path(path)
        raise Errors::Oops, help_text if !path.start_with?(home + File::SEPARATOR) || !File.file?(path)

        settings['ca'] = path
        context(settings)
      end
      value = nil
      if remember
        puts 'These passwords will be saved in your system password manager for this mailbox.'
        smtp_password = Prompts.read_prompt('SMTP app or Bridge password: ', secret: true)
        raise Errors::Oops, 'No password entered. Mail settings unchanged.' if smtp_password.empty?

        imap_password = Prompts.read_prompt('IMAP password (Enter for the same password): ', secret: true)
        value = JSON.generate({ 'SMTP' => smtp_password, 'IMAP' => imap_password.empty? ? smtp_password : imap_password })
      end
      save(settings, value)
      puts 'Saved the mail settings. Run setup --mail clear to remove them.'
    end
  end
end
