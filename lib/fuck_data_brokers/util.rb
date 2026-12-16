# frozen_string_literal: true

require 'json'

module FuckDataBrokers
  # Small helpers shared by every part of the tool. Records are plain hashes with string keys, read from and written to
  # JSON, and many of their values are empty strings or zero when unset: present? treats those as unset.
  module Util
    module_function

    # Unset: nil, false, an empty string, zero, or an empty list or hash.
    def blank?(value)
      case value
      when nil, false then true
      when String, Array, Hash then value.empty?
      when Numeric then value.zero?
      else false
      end
    end

    def present?(value)
      !blank?(value)
    end

    # The first value that is set, or the last one given.
    def pick(*values)
      values.find { |value| present?(value) } || values.last
    end

    WHITESPACE = /[[:space:]\x1c-\x1f]+/

    # The words of a text, split on any run of whitespace, as Python's str.split() does.
    def words(text)
      text.to_s.split(WHITESPACE).reject(&:empty?)
    end

    # A text with every run of whitespace made one space, and none at either end.
    def squash(text)
      words(text).join(' ')
    end

    # The lines of a text, split where Python's str.splitlines() splits them.
    def splitlines(text)
      text.to_s.split(/\r\n|[\n\r\v\f\x1c-\x1e\u0085\u2028\u2029]/, -1).tap { |lines| lines.pop if lines.last == '' }
    end

    # A pattern whose \w, \d and \s take every script, not only ASCII.
    def re(source, options = 0)
      Regexp.new('(?u)' + source, options)
    end

    # Like Python's str.isdecimal: one or more decimal digits from any script.
    def decimal?(text)
      text.is_a?(String) && text.match?(/\A\p{Nd}+\z/)
    end

    # The value of one decimal digit from any script. Every script's digits come in a run of ten that starts with zero.
    def digit_value(char)
      code = char.ord
      start = code
      start -= 1 while start.positive? && [start - 1].pack('U').match?(/\p{Nd}/)
      (code - start) % 10
    end

    # Items in the order of their keys, with items whose keys are equal kept in the order they came: Python's sorted().
    def stable_sort(items, &key)
      items.each_with_index.sort_by { |item, index| [key.call(item), index] }.map(&:first)
    end

    # JSON as the tool writes it: one space of indentation, every character as itself.
    def to_json(value, sort: false)
      JSON.pretty_generate(sort ? sorted(value) : value, indent: ' ')
    end

    def sorted(value)
      case value
      when Hash then value.keys.sort.to_h { |key| [key, sorted(value[key])] }
      when Array then value.map { |item| sorted(item) }
      else value
      end
    end

    # Bytes read from outside, as text: invalid UTF-8 becomes the replacement character.
    def text(bytes)
      bytes.to_s.dup.force_encoding(Encoding::UTF_8).scrub("�")
    end
  end
end
