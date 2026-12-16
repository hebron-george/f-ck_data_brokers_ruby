# frozen_string_literal: true

require 'digest'
require 'json'
require 'securerandom'
require 'socket'
require 'uri'
require_relative 'errors'
require_relative 'mailapi'

module FuckDataBrokers
  # Gmail API with a desktop OAuth client and a short-lived loopback callback.
  module Gmail
    module_function

    def encoded(data)
      [data].pack('m0').tr('+/', '-_').delete('=')
    end

    # One sign-in in the browser on this computer, answered on a port of 127.0.0.1 opened only for it.
    def authorization(client_id, remember)
      state, verifier = SecureRandom.urlsafe_base64(32), SecureRandom.urlsafe_base64(48)
      challenge = encoded(Digest::SHA256.digest(verifier))
      code = nil
      # The redirect always uses the numeric loopback address: a name lookup can block sign-in on a machine without local DNS.
      server = TCPServer.new('127.0.0.1', 0)
      begin
        redirect = 'http://127.0.0.1:' + server.addr[1].to_s + '/'
        args = { 'client_id' => client_id, 'redirect_uri' => redirect, 'response_type' => 'code', 'state' => state,
                 'scope' => 'https://www.googleapis.com/auth/gmail.send https://www.googleapis.com/auth/gmail.readonly',
                 'code_challenge' => challenge, 'code_challenge_method' => 'S256' }
        args.merge!('access_type' => 'offline', 'prompt' => 'consent') if remember
        puts "Open this Google sign-in link on this computer. Keep it private.\nhttps://accounts.google.com/o/oauth2/v2/auth?" + URI.encode_www_form(args)
        finish = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 300
        while code.nil? && Process.clock_gettime(Process::CLOCK_MONOTONIC) < finish
          next unless server.wait_readable(1)

          code = answer(server.accept, state)
        end
      ensure
        server.close
      end
      raise Errors::Oops, 'Google sign-in was declined or expired.' if Util.blank?(code)

      { 'code' => code, 'code_verifier' => verifier, 'redirect_uri' => redirect, 'grant_type' => 'authorization_code' }
    end

    # Answer one request to the loopback port. The sign-in code, when it is the request we are waiting for; nothing is logged,
    # since the request line contains the code.
    def answer(client, state)
      return nil unless client.wait_readable(5)

      line = client.gets.to_s
      method, target = line.split(' ')
      path, _, query = target.to_s.partition('?')
      params = URI.decode_www_form(query).group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
      if method != 'GET' || path != '/' || params['state'] != [state]
        client.write("HTTP/1.0 400 Invalid sign-in request\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nInvalid sign-in request")
        return nil
      end
      client.write("HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n" \
                   'Return to the terminal to check your sign-in. You can close this page.')
      params.fetch('code', [''])[0]
    rescue ArgumentError, SystemCallError, IOError
      nil
    ensure
      client.close
    end

    def google(settings, refresh = nil)
      secret = ENV['FDB_GMAIL_CLIENT_SECRET']
      raise Errors::Oops, 'Set FDB_GMAIL_CLIENT_SECRET from your Google desktop client registration.' if secret.nil? || secret.empty?

      fields = { 'client_id' => settings['client_id'], 'client_secret' => secret }
      if refresh
        fields.merge!('grant_type' => 'refresh_token', 'refresh_token' => refresh)
      else
        fields.merge!(authorization(settings['client_id'], settings['remember']))
      end
      MailAPI.request('oauth2.googleapis.com', '/token', { 'Content-Type' => 'application/x-www-form-urlencoded' }, URI.encode_www_form(fields))
    end

    # A signed-in Gmail mailbox.
    class Client
      HOST = 'gmail.googleapis.com'
      BASE = '/gmail/v1/users/me'

      attr_reader :address

      def host = HOST

      def initialize(token)
        @headers = { 'Authorization' => 'Bearer ' + token }
        @address = MailAPI.request(HOST, BASE + '/profile', @headers)['emailAddress']
      end

      def send_message(message)
        raw = Gmail.encoded(message.to_bytes("\r\n"))
        result = MailAPI.request(HOST, BASE + '/messages/send', @headers.merge('Content-Type' => 'application/json'), JSON.generate({ 'raw' => raw }))
        raise Errors::Oops, 'Gmail did not confirm acceptance. Check Sent before trying again.' if Util.blank?(result['id'])
      end

      def download(path)
        result = MailAPI.request(HOST, path + '?format=raw', @headers, limit: 24 * 1024 * 1024)
        raw = result['raw']
        raise Errors::Oops, 'Gmail did not return the requested message.' if !raw.is_a?(String) || raw.empty?
        raise Errors::Oops, 'Gmail returned unreadable mail.' unless raw.match?(/\A[A-Za-z0-9_-]*={0,2}\z/)

        (raw.tr('-_', '+/') + '=' * (-raw.delete('=').length % 4)).delete_suffix('===').unpack1('m')
      end

      def messages(since)
        MailAPI.message_list(HOST, Enumerator.new do |out|
          query = { 'labelIds' => 'INBOX', 'q' => 'after:' + [0, since.to_i].max.to_s, 'maxResults' => 100 }
          metadata = URI.encode_www_form([%w[format metadata], %w[metadataHeaders From], %w[metadataHeaders Subject], %w[metadataHeaders Message-ID]])
          visited = []
          loop do
            page = MailAPI.request(HOST, BASE + '/messages?' + URI.encode_www_form(query), @headers)
            (page['messages'] || []).each do |item|
              path = BASE + '/messages/' + MailAPI.message_id(item.fetch('id'))
              head = MailAPI.request(HOST, path + '?' + metadata, @headers)
              fields = head.fetch('payload').fetch('headers').to_h { |entry| [entry.fetch('name').downcase, entry.fetch('value')] }
              out << [fields['from'], fields['subject'], fields['message-id'], Integer(head.fetch('internalDate')) / 1000.0, -> { download(path) }]
            end
            token = page['nextPageToken']
            break if Util.blank?(token)
            raise Errors::Oops, 'Gmail repeated a page of mail.' if visited.include?(token)

            visited << token
            query['pageToken'] = token
          end
        end)
      end
    end
  end
end
