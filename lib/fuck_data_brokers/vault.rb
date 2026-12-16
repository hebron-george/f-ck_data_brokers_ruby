# frozen_string_literal: true

require 'digest'
require 'json'
require 'open3'
require 'timeout'
require_relative 'errors'
require_relative 'storage'

module FuckDataBrokers
  # Optional storage in the signed-in user's password manager. No plaintext fallback.
  module Vault
    # A helper program that said no.
    class CommandFailed < StandardError; end

    module_function

    def account(settings)
      # A different profile, login, server, TLS setting or OAuth registration gets a different entry.
      identity = JSON.generate([Storage.home.to_s, Util.sorted(settings)])
      'fuck-data-brokers/' + Digest::SHA256.hexdigest(identity)
    end

    def access(settings, action = 'read', value = '')
      key = account(settings)
      if Gem.win_platform?
        windows(key, action, value)
      elsif RUBY_PLATFORM.include?('darwin')
        mac(key, action, value)
      else
        # libsecret reads the secret from stdin. Never put it on a command line.
        args = { 'read' => ['lookup'], 'save' => ['store', '--label=Data broker mail'], 'clear' => ['clear'] }.fetch(action)
        run(['/usr/bin/secret-tool', *args, 'service', key], value)
      end
    rescue SystemCallError, IOError, Timeout::Error, EncodingError, CommandFailed, *PLATFORM_ERRORS
      raise Errors::Oops, 'Could not ' + action + ' the saved mail credential. Check your system password manager ' \
                          '(on Linux, secret-tool and a running Secret Service). You can also use environment variables.'
    end

    # Run a helper with the secret on its standard input, never on its command line.
    def run(command, input)
      output, status = Timeout.timeout(30) { Open3.capture2(*command, stdin_data: input.to_s, err: File::NULL) }
      raise CommandFailed, command.first unless status.success?

      output.force_encoding(Encoding::UTF_8)
    end

    # macOS Keychain, through the security command. Its interactive mode reads each command from standard input, so
    # the password never appears in the list of running programs.
    def mac(key, action, value)
      service = 'fuck-data-brokers'
      quote = ->(text) { '"' + text.gsub(/[\\"]/) { |char| '\\' + char } + '"' }
      case action
      when 'read'
        run(['/usr/bin/security', 'find-generic-password', '-s', service, '-a', key, '-w'], '').chomp
      when 'save'
        run(['/usr/bin/security', '-i'], 'add-generic-password -U -s ' + quote.call(service) + ' -a ' + quote.call(key) + ' -w ' + quote.call(value) + "\n")
        nil
      else
        begin
          run(['/usr/bin/security', 'delete-generic-password', '-s', service, '-a', key], '')
        rescue CommandFailed
          nil # already removed
        end
        nil
      end
    end

    # Windows Credential Manager, through its own C functions.
    def windows(key, action, value)
      require 'fiddle'
      require 'fiddle/import'
      api = WindowsCredentials
      generic, local_machine = 1, 2
      target = (key + "\0").encode('UTF-16LE')
      case action
      when 'save'
        data = value.b
        blob = Fiddle::Pointer.malloc([data.bytesize, 1].max, Fiddle::RUBY_FREE)
        blob[0, data.bytesize] = data unless data.empty?
        user = "Mail\0".encode('UTF-16LE')
        entry = api::Credential.malloc(Fiddle::RUBY_FREE)
        entry.Flags, entry.Type, entry.TargetName, entry.Comment = 0, generic, Fiddle::Pointer[target], 0
        entry.LastWritten = [0, 0]
        entry.CredentialBlobSize, entry.CredentialBlob, entry.Persist = data.bytesize, blob, local_machine
        entry.AttributeCount, entry.Attributes, entry.TargetAlias, entry.UserName = 0, 0, 0, Fiddle::Pointer[user]
        raise CommandFailed, 'CredWriteW' if api.CredWriteW(entry, 0).zero?

        nil
      when 'clear'
        return nil unless api.CredDeleteW(target, generic, 0).zero?
        return nil if Fiddle.win32_last_error == 1168 # already removed

        raise CommandFailed, 'CredDeleteW'
      else
        found = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP, Fiddle::RUBY_FREE)
        raise CommandFailed, 'CredReadW' if api.CredReadW(target, generic, 0, found).zero? || found.ptr.null?

        begin
          entry = api::Credential.new(found.ptr)
          entry.CredentialBlob.to_s(entry.CredentialBlobSize).force_encoding(Encoding::UTF_8)
        ensure
          api.CredFree(found.ptr)
        end
      end
    end

    if Gem.win_platform?
      require 'fiddle'
      require 'fiddle/import'

      # The Credential Manager's functions in advapi32.dll.
      module WindowsCredentials
        extend Fiddle::Importer
        dlload 'advapi32'
        Credential = struct(['unsigned long Flags', 'unsigned long Type', 'void* TargetName', 'void* Comment', 'unsigned long LastWritten[2]',
                             'unsigned long CredentialBlobSize', 'void* CredentialBlob', 'unsigned long Persist', 'unsigned long AttributeCount',
                             'void* Attributes', 'void* TargetAlias', 'void* UserName'])
        extern 'int CredWriteW(void*, unsigned long)'
        extern 'int CredDeleteW(void*, unsigned long, unsigned long)'
        extern 'int CredReadW(void*, unsigned long, unsigned long, void*)'
        extern 'void CredFree(void*)'
      end
    end
    PLATFORM_ERRORS = Gem.win_platform? ? [Fiddle::DLError] : []
  end
end
