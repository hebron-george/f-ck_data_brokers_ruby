# frozen_string_literal: true

require 'json'
require 'net/http'
require 'openssl'
require_relative 'errors'

module FuckDataBrokers
  # Bounded HTTPS calls to mail providers. Never forward credentials on redirects.
  module MailAPI
    # The provider answered with a status it should not have: its own error code, when it gave one, is in `code`.
    class Rejected < Errors::Oops
      attr_reader :status, :code

      def initialize(service, status, body)
        @status = status
        @code = ''
        begin
          value = JSON.parse(body.to_s)
          @code = value['error'] if value.is_a?(Hash) && value['error'].is_a?(String)
        rescue JSON::ParserError, JSON::NestingError, SystemStackError, EncodingError
          nil
        end
        super(service + ' refused the request (HTTP ' + status.to_s + '). Check your settings and permissions.')
      end
    end

    module_function

    # A message ID made safe for a URL path.
    def message_id(value)
      raise Errors::Oops, 'The provider returned an invalid message ID. Stopped reading mail.' if !value.is_a?(String) || value.empty? || ['.', '..'].include?(value)

      value.b.gsub(/[^A-Za-z0-9_.\-~]/n) { |byte| format('%%%02X', byte.ord) }
    end

    # The messages a provider lists, as [sender, subject, ident, arrived, download], with incomplete metadata turned into
    # a brief error that exposes no mail or sign-in data.
    def message_list(host, listed)
      # Only the provider's side is checked here: what the reader does with each message keeps its own errors.
      source = listed.each_entry
      Enumerator.new do |out|
        loop do
          item = begin
            sender, subject, ident, arrived, download = source.next
            raise ArgumentError unless [sender, subject, ident].all? { |value| value.nil? || value.is_a?(String) }

            [sender, subject, ident, arrived, download]
          rescue StopIteration
            break
          rescue ArgumentError, KeyError, TypeError, NoMethodError, RangeError, FloatDomainError
            raise Errors::Oops, 'Unexpected message details from ' + host + '. Stopped reading mail.'
          end
          out << item
        end
      end
    end

    class << self
      # What makes one HTTPS request: (host, path, headers, body) to [status, body]. The tests put a stand-in here.
      attr_accessor :transport
    end

    def https(host, path, headers, body, limit)
      Net::HTTP.start(host, 443, use_ssl: true, verify_mode: OpenSSL::SSL::VERIFY_PEER, open_timeout: 45, read_timeout: 45) do |http|
        request = body.nil? ? Net::HTTP::Get.new(path, headers) : Net::HTTP::Post.new(path, headers)
        request.body = body unless body.nil?
        data = +''.b
        response = http.request(request) do |answer|
          answer.read_body { |chunk| data << chunk if data.bytesize <= limit }
        end
        [response.code.to_i, data]
      end
    end
    self.transport = method(:https)

    def request(host, path, headers, body = nil, expect: [200], raw: false, limit: 1024 * 1024)
      # Only the host and the status appear in errors. A response or URL can contain mail or a credential.
      begin
        status, data = transport.call(host, path, headers, body, limit)
        raise Rejected.new(host, status, data[0, 8192]) unless expect.include?(status)
        raise Errors::Oops, 'Response from ' + host + ' was too large.' if data.bytesize > limit
        return data if raw

        value = JSON.parse(data)
        return value if value.is_a?(Hash)
      rescue Errors::Oops
        raise
      rescue SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError,
             JSON::ParserError, JSON::NestingError, EncodingError, SystemStackError
        raise Errors::Oops, 'Could not complete the request to ' + host + '. Check your connection and any sent mail before retrying.'
      end
      raise Errors::Oops, 'Unexpected response from ' + host + '.'
    end
  end
end
