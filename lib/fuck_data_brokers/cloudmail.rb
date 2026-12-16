# frozen_string_literal: true

require 'time'
require 'uri'
require_relative 'errors'
require_relative 'gmail'
require_relative 'mailapi'
require_relative 'mailsettings'
require_relative 'prompts'
require_relative 'vault'

module FuckDataBrokers
  # Delegated mail APIs for a person's own mailbox, using their own app registration.
  module CloudMail
    class << self
      # How long to wait between asks while a device sign-in is pending. The tests put a stand-in here.
      attr_accessor :pause
    end
    self.pause = ->(seconds) { sleep seconds }

    module_function

    def form(host, path, fields)
      MailAPI.request(host, path, { 'Content-Type' => 'application/x-www-form-urlencoded' }, URI.encode_www_form(fields))
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def microsoft(settings, refresh = nil)
      tenant = settings['tenant']
      raise Errors::Oops, 'Enter a Microsoft tenant ID or domain.' unless tenant.match?(/\A[a-zA-Z0-9-]+(?:[.][a-zA-Z0-9-]+)*\z/)

      host, path = 'login.microsoftonline.com', '/' + tenant + '/oauth2/v2.0/'
      fields = { 'client_id' => settings['client_id'] }
      return form(host, path + 'token', fields.merge('grant_type' => 'refresh_token', 'refresh_token' => refresh)) if refresh

      scope = 'User.Read Mail.Send Mail.Read' + (settings['remember'] ? ' offline_access' : '')
      grant = form(host, path + 'devicecode', fields.merge('scope' => scope))
      begin
        code, device = grant.fetch('user_code'), grant.fetch('device_code')
        raise ArgumentError if !code.is_a?(String) || !code.match?(/\A[A-Za-z0-9-]{4,24}\z/) || Util.blank?(device)

        delay = [1, Integer(grant.fetch('interval', 5))].max
        finish = monotonic + [Integer(grant.fetch('expires_in')), 900].min
      rescue KeyError, ArgumentError, TypeError
        raise Errors::Oops, 'Microsoft did not return a usable sign-in code.'
      end
      puts 'Open https://microsoft.com/devicelogin and enter ' + code + ' for this request. Keep the code private.'
      fields.merge!('grant_type' => 'urn:ietf:params:oauth:grant-type:device_code', 'device_code' => device)
      while monotonic + delay < finish
        pause.call(delay)
        begin
          return form(host, path + 'token', fields)
        rescue MailAPI::Rejected => e
          if e.code == 'slow_down'
            delay += 5
          elsif e.code != 'authorization_pending'
            raise Errors::Oops, 'Microsoft sign-in stopped. Check the app permissions and try again.'
          end
        end
      end
      raise Errors::Oops, 'The Microsoft sign-in code expired. Try again.'
    end

    # Percent-encoding with Python's urllib.parse.quote, which Graph's query strings use.
    def quote(text)
      text.to_s.b.gsub(/[^A-Za-z0-9_.\-~\/]/n) { |byte| format('%%%02X', byte.ord) }
    end

    # A signed-in Microsoft 365 or Outlook mailbox.
    class Graph
      HOST = 'graph.microsoft.com'
      INBOX = '/v1.0/me/mailFolders/inbox/messages'

      attr_reader :address

      def host = HOST

      def initialize(token)
        @headers = { 'Authorization' => 'Bearer ' + token }
        me = MailAPI.request(HOST, '/v1.0/me?$select=mail,userPrincipalName', @headers)
        @address = Util.pick(me['mail'], me['userPrincipalName'])
      end

      def send_message(message)
        data = [message.to_bytes("\r\n")].pack('m0')
        MailAPI.request(HOST, '/v1.0/me/sendMail', @headers.merge('Content-Type' => 'text/plain'), data, expect: [202], raw: true)
      end

      def messages(since)
        MailAPI.message_list(HOST, Enumerator.new do |out|
          date = Time.at([0, since].max).utc.strftime('%Y-%m-%dT%H:%M:%SZ')
          query = { '$select' => 'id,subject,from,internetMessageId,receivedDateTime', '$filter' => 'receivedDateTime ge ' + date, '$top' => 100 }
          path = INBOX + '?' + query.map { |key, value| CloudMail.quote(key) + '=' + CloudMail.quote(value) }.join('&')
          visited = []
          while path
            raise Errors::Oops, 'Microsoft Graph repeated a page of mail.' if visited.include?(path)

            visited << path
            page = MailAPI.request(HOST, path, @headers)
            raise Errors::Oops, 'Microsoft Graph returned no message list.' unless page['value'].is_a?(Array)

            page['value'].each do |item|
              # Each level must be an object, as Graph sends it: anything else is a page shaped unlike Graph's.
              from = item['from'] || {}
              raise TypeError unless from.is_a?(Hash)

              mailbox = from['emailAddress'] || {}
              raise TypeError unless mailbox.is_a?(Hash)

              sender = mailbox.fetch('address', '')
              stamp = item.fetch('receivedDateTime').sub(/\.\d+(?=Z|[+-])/, '')
              raise ArgumentError unless stamp.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:Z|[+-]\d\d:?\d\d)\z/)

              arrived = Time.iso8601(stamp).to_f
              url = '/v1.0/me/messages/' + MailAPI.message_id(item['id']) + '/$value'
              out << [sender, item['subject'], item['internetMessageId'], arrived, -> { MailAPI.request(HOST, url, @headers, raw: true, limit: 16 * 1024 * 1024) }]
            end
            link = page['@odata.nextLink']
            break if Util.blank?(link)

            next_page = Addresses.split_url(link)
            if next_page['scheme'] != 'https' || next_page['netloc'] != HOST || next_page['path'].downcase != INBOX.downcase
              raise Errors::Oops, 'Unexpected Microsoft Graph page link. Stopped reading mail.'
            end

            path = next_page['path'] + '?' + next_page['query']
          end
        end)
      end
    end

    PROVIDERS = { 'graph' => [method(:microsoft), Graph], 'gmail' => [Gmail.method(:google), Gmail::Client] }.freeze

    def verify_mailbox(actual, expected)
      return if actual.is_a?(String) && actual.downcase == expected.downcase

      raise Errors::Oops, 'The signed-in mailbox does not match your first email in setup. Sign in with the correct account.'
    end

    def configure(profile, provider, remember)
      settings = { 'transport' => provider, 'email' => profile['email'], 'client_id' => Prompts.ask('OAuth application client ID') }
      raise Errors::Oops, 'Enter the client ID from your own app registration.' if settings['client_id'].empty?

      settings['tenant'] = Prompts.ask('Microsoft tenant ID or domain', 'common') if provider == 'graph'
      refresh = nil
      if remember
        settings['remember'] = true
        _, refresh = sign_in(settings)
        raise Errors::Oops, 'No refresh token was issued. Check the app permissions and sign in again.' if Util.blank?(refresh)
      end
      MailSettings.save(settings, refresh)
      puts 'Saved the mail settings for ' + provider + '. Use setup --mail clear to remove them.'
    end

    def sign_in(settings, refresh = nil, access = nil)
      authorize, client = PROVIDERS.fetch(settings['transport'])
      tokens = access ? { 'access_token' => access } : authorize.call(settings, refresh)
      token = tokens['access_token']
      raise Errors::Oops, 'Sign-in did not provide an access token. Check the app permissions.' if !token.is_a?(String) || token.empty?

      mailbox = client.new(token)
      verify_mailbox(mailbox.address, settings['email'])
      renewed = tokens['refresh_token']
      raise Errors::Oops, 'Sign-in returned an invalid refresh token.' if !renewed.nil? && !renewed.is_a?(String)

      [mailbox, renewed]
    end

    def connect(settings, interactive: false)
      key = 'FDB_' + settings['transport'].upcase + '_ACCESS_TOKEN'
      access = ENV[key]
      return sign_in(settings, nil, access)[0] if Util.present?(access)

      if settings['remember']
        saved = Vault.access(settings)
        raise Errors::Oops, 'No saved sign-in. Run setup --mail again.' if Util.blank?(saved)

        client, renewed = sign_in(settings, saved)
        Vault.access(settings, 'save', renewed) if Util.present?(renewed) && renewed != saved
        return client
      end
      return sign_in(settings)[0] if interactive

      raise Errors::Oops, 'For unattended mail, run setup --mail ' + settings['transport'] + ' --remember or set ' + key + '.'
    end
  end
end
