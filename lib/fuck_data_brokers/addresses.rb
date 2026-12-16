# frozen_string_literal: true

require_relative 'util'

module FuckDataBrokers
  # Email and web addresses, read the way registries and brokers actually write them.
  module Addresses
    module_function

    def clean_email(value)
      # Only from the start of a run of address letters: a start inside one finds nothing the first did not, and trying
      # each made a long unbroken line cost the square of its length.
      found = value.to_s.match(/(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/)
      found ? found[0].downcase : ''
    end

    def email_domain(address)
      found = clean_email(address)
      found.include?('@') ? found.rpartition('@')[2] : ''
    end

    # Who a mail is from: the address inside <...>. One written into the name in front of it is not the sender:
    # "privacy@broker.example" <someone@elsewhere.example> is someone@elsewhere.example.
    def sender(header)
      parse_address(header.to_s).strip.downcase
    end

    # The address part of one "Name <address>" header value, as a mail program reads it: quoted names and (comments)
    # are skipped, and only the first of several addresses counts.
    def parse_address(text)
      plain, angle, depth, quoted, escaped = +'', nil, 0, false, false
      text.each_char do |char|
        if escaped
          escaped = false
          (angle || plain) << char unless quoted || depth.positive?
          next
        end
        case char
        when '\\' then escaped = true
        when '"' then quoted = !quoted unless depth.positive?
        when '('
          depth += 1 unless quoted
        when ')'
          depth -= 1 if depth.positive? && !quoted
        when '<'
          angle = +'' unless quoted || depth.positive?
        when '>'
          return angle.gsub(/\s+/, '') if angle && !quoted && depth.zero?
        when ','
          break unless quoted || depth.positive? || angle
        else
          next if quoted || depth.positive?

          (angle || plain) << char
        end
      end
      return '' if angle

      found = plain.strip
      found.include?(' ') ? found.split.last.to_s : found
    end

    # The domain of an address, only when all of it is a plain domain name. clean_email stops at the first character
    # it does not take, so x@broker.example_x.elsewhere.example, or the same with a Cyrillic letter, reads as broker.example;
    # here such a domain reads as nothing, so it never passes for the broker's.
    def plain_domain(address)
      local, _, domain = address.to_s.strip.downcase.rpartition('@')
      !local.empty? && domain.match?(/\A[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}\z/) ? domain : ''
    end

    # Words from a registry, a web page or a mail, safe to show: a control character in them could redraw or retitle the
    # window they are printed in.
    def printable(text)
      text.to_s.gsub(/[\x00-\x08\x0b-\x1f\x7f-\u009f]/, ' ')
    end

    # A plain web address, or nothing. Brokers often register theirs as "www.example.com" with no https:// in front.
    def web_address(value)
      url = value.to_s.strip.sub(/[;,.]+\z/, '')
      if !url.empty? && !url.match?(/\Ahttps?:\/\//i) && url.match?(/\A[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,}(?:[\/?#][^\s"<>]*)?\Z/)
        url = 'https://' + url
      end
      url.match?(/\Ahttps?:\/\/[^\s"<>]+\Z/i) ? url : ''
    end

    # The parts of a web address, read as leniently as Python's urllib.parse.urlsplit reads them: scheme, netloc,
    # path, query, fragment, and the host name in lower case (nil when there is none).
    def split_url(url)
      text = url.to_s.sub(/\A[\x00-\x20]+/, '').sub(/[\x00-\x20]+\z/, '').delete("\t\r\n")
      scheme = ''
      if (found = text.match(/\A([A-Za-z][A-Za-z0-9+.-]*):/))
        scheme, text = found[1].downcase, text[found[0].length..]
      end
      netloc = ''
      if text.start_with?('//')
        stop = text.index(/[\/?#]/, 2) || text.length
        netloc, text = text[2...stop], text[stop..]
      end
      text, _, fragment = text.partition('#')
      path, _, query = text.partition('?')
      host = netloc.rpartition('@')[2]
      host = host.start_with?('[') ? host[1...(host.index(']') || host.length)].to_s : host.split(':', 2).first.to_s
      { 'scheme' => scheme, 'netloc' => netloc, 'path' => path, 'query' => query, 'fragment' => fragment, 'hostname' => host.empty? ? nil : host.downcase }
    end

    # Where the broker takes privacy requests: its registered privacy page, or failing that its website. Always https:
    # the person types their name and address into this page, and a registry that wrote http:// would send that unencrypted.
    def form_url(broker)
      url = Util.pick(web_address(broker['rights_url']), web_address(broker['website']))
      url.sub(/\Ahttp:\/\//i, 'https://')
    end
  end
end
