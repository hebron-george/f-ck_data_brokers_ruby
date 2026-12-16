# frozen_string_literal: true

require 'securerandom'
require 'socket'
require_relative 'util'

module FuckDataBrokers
  # Plain-text email, built and read without any library beyond Ruby itself: the letters the tool writes, and the
  # replies it reads from a mailbox (headers, encoded words, multipart bodies, transfer encodings and character sets).
  module Mime
    MAX_LINE = 78

    # One message, or one part of a multipart message.
    class Message
      attr_reader :headers, :parts
      attr_accessor :payload

      def initialize(headers = [], payload = '', parts = nil)
        @headers, @payload, @parts = headers, payload, parts
      end

      # The first header of this name, decoded, or nil.
      def [](name)
        found = @headers.find { |key, _| key.casecmp?(name) }
        found && Mime.decode_header(found[1])
      end

      def []=(name, value)
        @headers.reject! { |key, _| key.casecmp?(name) }
        @headers << [name, value.to_s]
      end

      def get_all(name)
        @headers.select { |key, _| key.casecmp?(name) }.map { |_, value| Mime.decode_header(value) }
      end

      def content_type
        type = raw_header('Content-Type').to_s.split(';').first.to_s.strip.downcase
        type.match?(%r{\A[a-z0-9!#$&^_.+-]+/[a-z0-9!#$&^_.+-]+\z}) ? type : 'text/plain'
      end

      def maintype = content_type.split('/').first
      def subtype = content_type.split('/').last
      def multipart? = !@parts.nil?

      def param(name, header = 'Content-Type')
        Mime.params(raw_header(header).to_s)[name.downcase]
      end

      def attachment?
        raw_header('Content-Disposition').to_s.split(';').first.to_s.strip.casecmp?('attachment')
      end

      # This part and every part inside it, depth first.
      def walk(&block)
        return enum_for(:walk) unless block

        yield self
        (@parts || []).each { |part| part.walk(&block) }
      end

      # The part that is the body: the most preferred text type, outside attachments, as Python's get_body finds it.
      def body_part(preference = %w[plain html])
        best, rank = nil, preference.size
        each_body_candidate(self, preference) do |priority, part|
          if priority < rank
            best, rank = part, priority
            break if priority.zero?
          end
        end
        best
      end

      def each_body_candidate(part, preference, &block)
        return if part.attachment?

        if part.maintype == 'text'
          yield preference.index(part.subtype), part if preference.include?(part.subtype)
          return
        end
        return unless part.maintype == 'multipart' && part.multipart?

        part.parts.each { |inner| each_body_candidate(inner, preference, &block) }
      end

      # The decoded content of a text part, as text.
      def content
        data = decoded_payload
        return data unless maintype == 'text'

        charset = param('charset') || 'us-ascii'
        encoding = Mime.encoding(charset)
        raise ArgumentError, "unknown encoding: #{charset}" unless encoding

        text = data.dup.force_encoding(encoding)
        text = text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�") unless encoding == Encoding::UTF_8
        text.scrub("�")
      end

      def decoded_payload
        data = @payload.to_s.b
        case raw_header('Content-Transfer-Encoding').to_s.strip.downcase
        when 'base64' then data.delete("^A-Za-z0-9+/=").unpack1('m')
        when 'quoted-printable' then data.gsub("\r\n", "\n").unpack1('M')
        else data
        end
      end

      def raw_header(name)
        found = @headers.find { |key, _| key.casecmp?(name) }
        found && found[1]
      end

      # The message as it is written to a file: header lines, a blank line, then the body.
      def to_s(linesep = "\n")
        lines = @headers.map { |name, value| Mime.fold(name, value) }
        text = lines.join("\n") + "\n\n" + @payload.to_s
        linesep == "\n" ? text : text.gsub(/\r?\n/, linesep)
      end

      def to_bytes(linesep = "\n")
        to_s(linesep).b
      end
    end

    module_function

    # A plain-text email. With cte nil the transfer encoding is chosen as Python's email package chooses it:
    # 7bit for short ASCII lines, 8bit for short lines with other letters, quoted-printable otherwise.
    def build(from:, to:, subject:, body:, cte: nil)
      text = body.to_s.gsub(/\r\n?/, "\n")
      text += "\n" unless text.end_with?("\n")
      lines = text.split("\n")
      short = lines.all? { |line| line.bytesize <= MAX_LINE }
      cte ||= if short && text.ascii_only? then '7bit'
              elsif short then '8bit'
              else 'quoted-printable'
              end
      payload = cte == 'quoted-printable' ? quoted_printable(text) : text
      cte = '7bit' if cte == '8bit' && text.ascii_only?
      headers = [['From', from.to_s], ['To', to.to_s], ['Subject', subject.to_s],
                 ['Content-Type', 'text/plain; charset="utf-8"'], ['Content-Transfer-Encoding', cte], ['MIME-Version', '1.0']]
      Message.new(headers, payload)
    end

    def quoted_printable(text)
      encoded = [text.b].pack('M')
      encoded.end_with?("=\n") && text.end_with?("\n") ? encoded.delete_suffix("=\n") : encoded
    end

    # A header line, folded at spaces near 78 characters, with any non-ASCII text as encoded words.
    def fold(name, value)
      value = value.to_s
      unless value.ascii_only?
        chunks = value.each_char.each_with_object([+'']) do |char, list|
          list << +'' if (list.last + char).bytesize > 45
          list.last << char
        end
        return name + ': ' + chunks.map { |chunk| '=?utf-8?b?' + [chunk].pack('m0') + '?=' }.join("\n ")
      end
      line, out = name + ':', []
      value.split(/(?<= )/).each do |word|
        if line.length + word.length + 1 > MAX_LINE && line.length > name.length + 1
          out << line.rstrip
          line = ' ' + word
        else
          line += (line.length == name.length + 1 ? ' ' : '') + word
        end
      end
      (out << line).join("\n ")
    end

    # A message read from the bytes a mail server gives.
    def parse(raw)
      text = raw.to_s.b
      split = text.index(/\r?\n\r?\n/n)
      head, body = split ? [text[0...split], text[split..].sub(/\A\r?\n\r?\n/n, '')] : [text, '']
      head = '' if split.nil? && !text.match?(/\A[^\s:]+:/n)
      body = text if head.empty? && split.nil?
      headers = []
      head.split(/\r?\n/n).each do |line|
        if line.match?(/\A[ \t]/n) && headers.any?
          headers.last[1] = headers.last[1] + ' ' + line.strip
        elsif (found = line.match(/\A([^\s:]+):[ \t]*(.*)\z/mn))
          headers << [found[1].force_encoding(Encoding::UTF_8), Util.text(found[2]).strip]
        end
      end
      message = Message.new(headers, body)
      if message.maintype == 'multipart' && (boundary = message.param('boundary'))
        parts = split_parts(body, boundary)
        message = Message.new(headers, body, parts.map { |part| parse(part) })
      elsif message.content_type == 'message/rfc822'
        message = Message.new(headers, body, [parse(body)])
      end
      message
    end

    # The parts between a multipart body's boundary lines, up to the closing one.
    def split_parts(body, boundary)
      open_line, close_line = '--' + boundary, '--' + boundary + '--'
      parts, current = [], nil
      body.split(/(?<=\n)/n).each do |line|
        bare = line.sub(/[ \t]*\r?\n\z/n, '').force_encoding(Encoding::UTF_8)
        if bare == close_line
          parts << current if current
          return parts.map { |part| part.sub(/\r?\n\z/n, '') }
        elsif bare == open_line
          parts << current if current
          current = +''.b
        elsif current
          current << line
        end
      end
      parts << current if current
      parts.map { |part| part.sub(/\r?\n\z/n, '') }
    end

    # The parameters of a structured header such as Content-Type, with names in lower case.
    def params(value)
      found = {}
      value.scan(/;\s*([A-Za-z0-9*_.-]+)\s*=\s*("(?:[^"\\]|\\.)*"|[^;]*)/) do |name, raw|
        raw = raw.strip
        raw = raw[1...-1].gsub(/\\(.)/, '\1') if raw.start_with?('"') && raw.end_with?('"') && raw.length > 1
        found[name.downcase] ||= raw
      end
      found
    end

    # A header value with its encoded words (=?charset?B?...?= and =?charset?Q?...?=) turned into text.
    def decode_header(value)
      text = value.to_s.gsub(/(\?=)\s+(?==\?)/, '\1')
      text.gsub(/=\?([^?\s]+)\?([BbQq])\?([^?\s]*)\?=/) do
        charset, kind, data = Regexp.last_match(1), Regexp.last_match(2).upcase, Regexp.last_match(3)
        bytes = kind == 'B' ? data.unpack1('m') : data.tr('_', ' ').gsub(/=([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }.b
        encoding = encoding(charset.split('*').first)
        next Regexp.last_match(0) unless encoding

        decoded = bytes.dup.force_encoding(encoding)
        decoded = decoded.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�") unless encoding == Encoding::UTF_8
        decoded.scrub("�")
      end
    end

    def encoding(charset)
      name = charset.to_s.strip.downcase
      name = 'us-ascii' if name.empty?
      Encoding.find(name == 'us-ascii' ? 'utf-8' : name)
    rescue ArgumentError
      nil
    end

    # A date header for now, in the form mail uses.
    def date(time = Time.now)
      time.strftime('%a, %d %b %Y %H:%M:%S %z')
    end

    # A message ID unique to this message, at the sender's domain.
    def message_id(domain)
      '<' + Time.now.strftime('%Y%m%d%H%M%S') + '.' + SecureRandom.hex(8) + '@' + domain + '>'
    end
  end
end
