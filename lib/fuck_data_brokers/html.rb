# frozen_string_literal: true

require 'json'
require 'set'
require_relative 'storage'

module FuckDataBrokers
  # HTML as a browser reads it, without any library beyond Ruby itself: character references (the whole HTML5 table,
  # in data/html_entities.json) and the start tags, end tags and text of a page.
  module Html
    TABLES = JSON.parse(File.read(Storage::DATA.join('html_entities.json'), encoding: 'UTF-8'))
    ENTITIES = TABLES['entities'].freeze
    INVALID_CHARREFS = TABLES['invalid_charrefs'].transform_keys(&:to_i).freeze
    INVALID_CODEPOINTS = Set.new(TABLES['invalid_codepoints']).freeze
    CHARREF = /&(#[0-9]+;?|#[xX][0-9a-fA-F]+;?|[^\t\n\f <&#;]{1,32};?)/

    module_function

    # Every character reference in a text turned into the character, as Python's html.unescape does.
    def unescape(text)
      text = text.to_s
      return text unless text.include?('&')

      text.gsub(CHARREF) { replace_charref(Regexp.last_match(1)) }
    end

    def replace_charref(ref)
      if ref.start_with?('#')
        number = ref[1].match?(/[xX]/) ? ref[2..].delete_suffix(';').to_i(16) : ref[1..].delete_suffix(';').to_i
        return INVALID_CHARREFS[number] if INVALID_CHARREFS.key?(number)
        return "�" if (0xD800..0xDFFF).cover?(number) || number > 0x10FFFF
        return '' if INVALID_CODEPOINTS.include?(number)

        return [number].pack('U')
      end
      return ENTITIES[ref] if ENTITIES.key?(ref)

      (ref.length - 1).downto(2) do |size|
        return ENTITIES[ref[0, size]] + ref[size..] if ENTITIES.key?(ref[0, size])
      end
      '&' + ref
    end

    ATTRIBUTE = /((?<=['"\s\/])[^\s\/>][^\s\/=>]*)(\s*=+\s*('[^']*'|"[^"]*"|(?!['"])[^>\s]*))?(?:\s|\/(?!>))*/m
    RAW_TEXT = %w[script style].freeze

    # Walk a page, as Python's html.parser walks it: `start` gets each start tag and its attributes (lower-case names,
    # unescaped values, nil for an attribute with no value), `data` each run of text, `finish` each end tag.
    def parse(page, start:, data:, finish:)
      at = 0
      while at < page.length
        opening = page.index('<', at)
        unless opening
          data.call(unescape(page[at..]))
          break
        end
        data.call(unescape(page[at...opening])) if opening > at
        at = opening
        rest = page[at..]
        if rest.start_with?('<!--')
          close = page.index('-->', at + 4)
          at = close ? close + 3 : page.length
        elsif rest.match?(/\A<[!?]/)
          close = page.index('>', at)
          at = close ? close + 1 : page.length
        elsif (found = rest.match(/\A<\/([a-zA-Z][^\t\n\r\f \/>]*)[^>]*>/))
          finish.call(found[1].downcase)
          at += found[0].length
        elsif (found = rest.match(/\A<([a-zA-Z][^\t\n\r\f \/>\x00]*)/))
          tag = found[1].downcase
          close = tag_end(page, at + found[0].length)
          attributes = []
          inside = page[(at + found[0].length)...close]
          inside.scan(ATTRIBUTE) do |name, _assigned, value|
            if value && (value.start_with?("'") && value.end_with?("'") || value.start_with?('"') && value.end_with?('"')) && value.length > 1
              value = value[1...-1]
            end
            attributes << [name.downcase, value && unescape(value)]
          end
          start.call(tag, attributes)
          at = [close + 1, page.length].min
          if RAW_TEXT.include?(tag)
            ending = page.index(/<\/#{tag}\s*>/i, at)
            at = ending || page.length
          end
        else
          data.call('<')
          at += 1
        end
      end
    end

    # Where a start tag ends: the first ">" outside a quoted attribute value.
    def tag_end(page, at)
      quote = nil
      while at < page.length
        char = page[at]
        if quote
          quote = nil if char == quote
        elsif ['"', "'"].include?(char)
          quote = char if page[at - 1].match?(/[=\s]/)
        elsif char == '>'
          return at
        end
        at += 1
      end
      page.length
    end
  end
end
