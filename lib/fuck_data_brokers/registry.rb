# frozen_string_literal: true

require 'digest'
require 'json'
require 'net/http'
require 'pathname'
require 'uri'
require_relative 'addresses'
require_relative 'clock'
require_relative 'errors'
require_relative 'laws'
require_relative 'storage'
require_relative 'util'
require_relative 'version'

module FuckDataBrokers
  # The broker list: official registries, reviewed reports and platforms, merged into one entry per company.
  module Registry
    REGISTRY_URL = 'https://cppa.ca.gov/data_broker_registry/registry.csv'

    # A download that did not work, with the server's own status.
    class HTTPError < StandardError
      attr_reader :code

      def initialize(code, reason)
        @code = code
        super('HTTP Error ' + code.to_s + ': ' + reason.to_s)
      end
    end

    module_function

    # The rows of a CSV file, read as Python's csv module reads them: commas, "quoted, fields", "" inside quotes,
    # and line breaks inside quoted fields.
    def csv_rows(text)
      text = text.chars # indexing a UTF-8 string walks it from the start each time; an array does not
      rows, row, field, quoted, at, started = [], [], +'', false, 0, false
      while at < text.length
        char = text[at]
        if quoted
          if char == '"' && text[at + 1] == '"'
            field << '"'
            at += 1
          elsif char == '"'
            quoted = false
          else
            field << char
          end
        elsif char == '"' && field.empty?
          quoted = started = true
        elsif char == ','
          row << field
          field, started = +'', true
        elsif ["\r", "\n"].include?(char)
          at += 1 if char == "\r" && text[at + 1] == "\n"
          row << field if started || !field.empty? || row.any?
          rows << row
          row, field, started = [], +'', false
        else
          field << char
          started = true
        end
        at += 1
      end
      row << field if started || !field.empty? || row.any?
      rows << row unless row.empty?
      rows
    end

    # Split a registry CSV into its rows and a way to find a column by its heading.
    def rows_of(text)
      rows = csv_rows(text.delete_prefix("﻿"))
      raise Errors::Oops, 'The registry file is empty.' if rows.empty?

      header = rows[0].map { |title| Util.squash(title.downcase) }
      column = lambda do |test|
        index = header.index { |title| test.call(title) }
        raise Errors::Oops, 'The registry changed its columns. Nothing was imported.' unless index

        index
      end
      [rows[1..], column]
    end

    def cell(row, index)
      index < row.size ? row[index].strip : ''
    end

    # One reader for every registry. Nothing is invented: a row without a proper number and a name is skipped.
    # `columns` finds the number, name, email, website and rights headings, in that order.
    def reader(prefix, source, good, columns, rights_of)
      lambda do |text|
        rows, column = rows_of(text)
        at, brokers = columns.map { |test| column.call(test) }, {}
        rows.each do |row|
          number, name, mail, site, rights = at.map { |index| cell(row, index) }
          next unless good.call(number) && !Util.words(name).empty?

          brokers[prefix + number.downcase] = { 'name' => Util.squash(Addresses.printable(name))[0, 200], 'email' => Addresses.clean_email(mail), 'website' => site[0, 300],
                                                'rights_url' => rights_of.call(rights, site[0, 300]), 'source' => source }
        end
        brokers
      end
    end

    def page_or_site(rights, site)
      Addresses.web_address(rights[0, 300]).empty? ? site : rights[0, 300]
    end

    DIGITS = ->(text) { text.match?(/\A\d+\z/) }
    HEADING = ->(heading) { ->(title) { title == heading } }

    READ_REGISTRY = reader('ca-', 'california registry', DIGITS,
                           [->(h) { h.start_with?('broker id') }, ->(h) { h.start_with?('data broker name') }, ->(h) { h.include?('primary contact email') },
                            ->(h) { h.start_with?('data broker primary website') && !h.include?('exercise') }, ->(h) { h.include?('how consumers can exercise') }],
                           ->(rights, _site) { rights.empty? ? '' : Util.words(rights).first.to_s[0, 300] })
    READ_OREGON = reader('or-', 'oregon registry', ->(text) { text.match?(/\A[A-Za-z]+-\d+\z/) },
                         ['license no.', 'facility name', 'opt out email', 'opt out website', 'opt out other methods'].map(&HEADING), method(:page_or_site))
    READ_TEXAS = reader('tx-', 'texas registry', DIGITS,
                        ['registration number', 'full legal name', 'data broker email address', 'website', 'consumer rights link'].map(&HEADING), method(:page_or_site))

    def read_registry(text) = READ_REGISTRY.call(text)
    def read_oregon(text) = READ_OREGON.call(text)
    def read_texas(text) = READ_TEXAS.call(text)

    # Every place the list comes from. Each is an official public registry: a company is on this list because a
    # government record says it is a data broker, never because a program guessed. Earlier sources win when the same
    # company is registered in more than one place. To add a registry, add a reader above and one line here.
    #
    # "url" is set only where the registry's website allows programs to fetch the file. Oregon's website asks
    # programs not to fetch from it, and Texas offers its list only as a download from a web page, so a person
    # downloads those two from the official page and runs:  update-list --from or=file.csv --from tx=file.csv
    SOURCES = [
      { 'key' => 'ca', 'name' => 'California Privacy Protection Agency data broker registry', 'page' => 'https://cppa.ca.gov/data_broker_registry/', 'url' => REGISTRY_URL, 'read' => READ_REGISTRY, 'least' => 100 },
      { 'key' => 'or', 'name' => 'Oregon Division of Financial Regulation data broker registry', 'page' => 'https://dfr.oregon.gov/business/licensing/data-broker-registry', 'url' => '', 'read' => READ_OREGON, 'least' => 50 },
      { 'key' => 'tx', 'name' => 'Texas Secretary of State data broker registry', 'page' => 'https://texas-sos.appianportalsgov.com/data-broker-registry', 'url' => '', 'read' => READ_TEXAS, 'least' => 50 }
    ].freeze
    REGISTRY_CREDIT = 'Official registries: ' + SOURCES.map { |source| source['name'] }.join('; ') + ".\n" \
                      'Additional sources: reviewed international broker reports and platforms checked against their own pages.'

    class << self
      # The lists shipped with the tool. The tests point these elsewhere.
      attr_accessor :bundled_list, :more_list, :apps_list
    end
    self.bundled_list = Storage::DATA.join('brokers.json')
    self.more_list = Storage::DATA.join('more_brokers.json')
    self.apps_list = Storage::DATA.join('platforms.json')

    # A fingerprint of the lists that came with this copy of the tool. An update, or a newer list pulled, changes it.
    def shipped
      Digest::SHA256.hexdigest([bundled_list, more_list, apps_list].map { |file| file.exist? ? File.binread(file) : '' }.join("\0"))[0, 16]
    end

    # A company name boiled down, so "Acme Data, Inc." and "ACME DATA LLC" are seen as the same company.
    def name_key(name)
      text = name.to_s.downcase.sub(/\bd\/?b\/?a\b.*\z/m, '')
      text = text.gsub(/[^a-z0-9 ]/, ' ')
      text = text.gsub(/\b(?:inc|incorporated|llc|corp|corporation|co|company|ltd|limited|lp|llp|plc|gmbh|bv|the)\b/, ' ')
      Util.squash(text)
    end

    # The legal forms name_key drops, by the kind of company each makes: "Atlas Data, Inc." and "Atlas Data GmbH" boil down
    # alike, and are two companies in two countries.
    LEGAL_FORMS = { 'inc' => 'us', 'incorporated' => 'us', 'llc' => 'us', 'corp' => 'us', 'corporation' => 'us', 'co' => 'us', 'company' => 'us', 'lp' => 'us', 'llp' => 'us',
                    'ltd' => 'uk', 'limited' => 'uk', 'plc' => 'uk', 'gmbh' => 'de', 'bv' => 'nl' }.freeze
    # Domains many companies share, so naming the same one says nothing about being one company.
    SHARED_DOMAINS = %w[gmail.com outlook.com hotmail.com yahoo.com onetrust.com].freeze

    # The kinds of company a name's legal form says it is, if it says: ['us'] for "Atlas Data, Inc.", ['de'] for "Atlas Data GmbH".
    def legal_forms(name)
      text = name.to_s.downcase.sub(/\bd\/?b\/?a\b.*\z/m, '').gsub(/[^a-z0-9 ]/, ' ')
      Util.words(text).filter_map { |word| LEGAL_FORMS[word] }.uniq
    end

    # The domains an entry names in its address, website and rights page, each as the name a company registers:
    # privacy.atlas.example.com and atlas.example.com are both example.com's, and shop.example.co.uk is example.co.uk.
    def domains(entry)
      out = []
      [entry['email'], entry['website'], entry['rights_url']].each do |value|
        value.to_s.downcase.split(/[;,\s]+/).each do |part|
          host = part.include?('@') ? part.rpartition('@')[2] : part.sub(/\A[a-z]+:\/\//, '').split('/', -1).first.to_s
          labels = host.split('.').reject(&:empty?)
          size = labels.size >= 3 && labels[-1].length == 2 && %w[co com org net ac gov].include?(labels[-2]) ? 3 : 2
          out << labels.last(size).join('.') if labels.size >= size
        end
      end
      out.uniq - SHARED_DOMAINS
    end

    # Whether `other`, whose name boils down like `first`'s, is the same company: then it gets no letter of its own, and
    # `first`'s letter may go to the address `other` lists. A wrong yes sends one company's letter, with the person's name
    # and lookup details, to another company's mailbox (issue 112). A wrong no sends one company two letters, each to an
    # address it registered itself. On the lists today, 19 entries share a name with an earlier one and no domain: a
    # parent's address, a privacy-request service's, an older domain.
    def one_company(first, other)
      # Kept apart only when the legal forms say two countries' companies and no domain joins them: a shared domain alone
      # would split all 19, and their letters already reach the right company.
      a, b = legal_forms(first['name']), legal_forms(other['name'])
      a.empty? || b.empty? || (a & b).any? || (domains(first) & domains(other)).any?
    end

    # Download a registry politely: say who is asking, and tell the server what we already have so an
    # unchanged file costs it nothing. Returns [nil, known] when the file has not changed.
    def fetch(url, known = nil)
      headers = { 'Accept' => 'text/csv,*/*', 'User-Agent' => 'fuck_data_brokers/' + VERSION + ' (public registry list updater)' }
      { 'etag' => 'If-None-Match', 'last_modified' => 'If-Modified-Since' }.each do |field, header|
        headers[header] = known[field] if known && Util.present?(known[field])
      end
      response = get(url, headers)
      return [nil, known] if response.code == '304'
      raise HTTPError.new(response.code.to_i, response.message) unless response.is_a?(Net::HTTPSuccess)

      text = Util.text(response.body.to_s[0, 16 * 1024 * 1024])
      [text, { 'etag' => response['ETag'] || '', 'last_modified' => response['Last-Modified'] || '' }]
    end

    # A GET that follows redirects, as a browser would, up to ten of them.
    def get(url, headers, limit = 10)
      uri = URI(url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 60, read_timeout: 60) do |http|
        response = http.request(Net::HTTP::Get.new(uri, headers))
        if response.is_a?(Net::HTTPRedirection) && response['Location'] && limit.positive?
          return get(URI.join(url, response['Location']).to_s, headers, limit - 1)
        end

        response
      end
    end

    # Companies on no registry. A reported broker needs a name, a way to reach it, and evidence. A platform (its key
    # starts with "app-") is a company you may hold an account with; what is listed was read on its own pages, linked as evidence. One that holds people of one place says so in "only"; nobody living elsewhere writes to it.
    # One that sells the contact details of people at work says so with "business": nobody writes to it unless they turn that on (issue #94).
    # An entry that is left out is named in `problems`, when one is given, so a bad line in the list is seen instead of vanishing silently.
    def read_more(problems = nil)
      brokers = {}
      [[more_list, 'brokers', 'more-', 'reported, with evidence'], [apps_list, 'platforms', 'app-', 'platform, read on its own pages']].each do |file, group, prefix, source|
        entries = file.exist? ? (JSON.parse(File.read(file, encoding: 'UTF-8'))[group] || []) : []
        entries.each do |entry|
          name, email = Util.squash(Addresses.printable(entry['name'] || '')), Addresses.clean_email(entry['email'])
          reachable = Util.present?(email) || Util.present?(Addresses.web_address(entry['rights_url'])) || Util.present?(Addresses.web_address(entry['website']))
          if Util.present?(name_key(name)) && reachable && Util.present?(Addresses.web_address(entry['evidence']))
            key = prefix + name_key(name).tr(' ', '-')
            broker = { 'name' => name[0, 200], 'email' => email, 'website' => entry['website'].to_s[0, 300], 'rights_url' => entry['rights_url'].to_s[0, 300], 'source' => source }
            %w[delete_url export_url].each do |field|
              broker[field] = Addresses.web_address(entry[field]) if Util.present?(Addresses.web_address(entry[field]))
            end
            broker['only'] = (entry['only'] & Laws::PLACES.keys).uniq.sort if Util.present?(entry['only'])
            broker['business'] = true if entry['business'] == true
            # Some published email routes specify the wording to use in the subject (issue 24).
            if group == 'brokers' && Util.present?(email) && Util.present?(entry['request_subject'])
              broker['request_subject'] = Util.squash(Addresses.printable(entry['request_subject']))[0, 150]
            end
            brokers[key] = broker
          elsif problems
            reason = if Util.blank?(name_key(name)) then 'it has no name'
                     elsif !reachable then 'it has no way to reach it (no email, rights_url or website)'
                     else 'its evidence is not a web address'
                     end
            problems << source + ': left out ' + Util.pick(name, 'an unnamed entry') + ' because ' + reason
          end
        end
      end
      brokers
    end

    # Build the list from every source. A source that fails, or comes back nearly empty, keeps what it had
    # last time, so one broken registry never empties the list. `files` gives a downloaded file for a source
    # that is refreshed by hand. Returns the list and what went wrong.
    def gather(old = nil, fetcher: nil, conditional: true, files: nil)
      old, fetcher, files = old || {}, fetcher || method(:fetch), files || {}
      old_brokers, old_sources = old['brokers'] || {}, old['sources'] || {}
      brokers, sources, problems = {}, {}, []
      SOURCES.each do |source|
        key = source['key']
        kept = old_brokers.select { |k, _| k.start_with?(key + '-') }.transform_values(&:dup)
        known = old_sources[key] || {}
        seen, captured = known, known['captured'] || ''
        begin
          if files.key?(key)
            found = source['read'].call(Util.text(File.binread(files[key])).delete_prefix("﻿"))
            captured = Clock.day(Clock.now)
          elsif Util.present?(source['url'])
            text, seen = fetcher.call(source['url'], conditional && kept.any? ? known : nil)
            found = text.nil? ? kept : source['read'].call(text)
          else
            found = kept # refreshed by hand; nothing is fetched
          end
          raise Errors::Oops, 'it returned only ' + found.size.to_s + ' brokers' if !found.equal?(kept) && found.size < source['least']
        rescue StandardError => e
          problems << source['name'] + ': ' + (e.message.empty? ? e.class.name : e.message)[0, 160]
          found, seen, captured = kept, known, known['captured'] || ''
        end
        brokers.merge!(found)
        sources[key] = { 'name' => source['name'], 'page' => source['page'], 'url' => source['url'], 'brokers' => found.size,
                         'etag' => (seen || {})['etag'] || '', 'last_modified' => (seen || {})['last_modified'] || '', 'captured' => captured }
      end
      brokers.merge!(read_more(problems))
      # The same company registered in two places is written to once. The first source to list it keeps it. A name alone does
      # not make two entries one company: one_company decides, and companies it keeps apart each keep their own letter.
      order, first, aliases = SOURCES.map { |source| source['key'] } + ['more'], {}, corrections()['same'] || {}
      brokers.keys.sort_by { |k| [order.index(k.split('-').first) || order.size, k] }.each do |key|
        broker = brokers[key]
        broker.delete('same_as')
        name = Util.pick(name_key(broker['name']), key)
        same = (first[name] || []).find { |kept| one_company(brokers[kept], broker) } || key
        (first[name] ||= []) << key if same == key
        # A registry's typo can hide the same company from the name match; "same" in more_brokers.json says so by hand.
        alias_key = ((aliases[key] || {})['as'] || '').to_s
        if brokers.key?(alias_key) && alias_key != key && Util.blank?(brokers[alias_key]['same_as'])
          same = alias_key
          first[name] = first[name].map { |kept| kept == key ? alias_key : kept } # later entries with this name point at the company, not at this copy
        end
        broker['same_as'] = same if same != key
      end
      [{ 'brokers' => brokers, 'sources' => sources }, problems]
    end

    # What people found when a registry was wrong, kept in more_brokers.json: "dead", "found" and "same".
    def corrections
      more_list.exist? ? JSON.parse(File.read(more_list, encoding: 'UTF-8')) : {}
    end

    # The one address a company is written to, out of every working address the registries list for it.
    # `listed` holds [registry, address] pairs, the company's own entry first: 'ca' is California's "primary contact
    # email address", 'or' is Oregon's "opt out email", 'tx' is Texas's "data broker email address". Dead addresses
    # are already left out, and the list is empty when none is left.
    # Oregon's is the only one a registry asks for as the place to send an opt-out, so it wins, unless the company
    # wrote another department's mailbox there (accounts, billing, sales, tax). Otherwise the first one listed.
    def designated(listed)
      listed.each do |registry, address|
        return address if registry == 'or' && !address.split('@').first.to_s.downcase.match?(/account|billing|sales|tax/)
      end
      listed.empty? ? '' : listed[0][1]
    end

    # One entry per company. An address in "dead" (more_brokers.json) cannot receive mail, or answers that it is not read
    # for privacy requests: the company keeps the address another registry lists for it, or none, and then its form is the way in.
    # A company left with no address takes the one in "found", read on its own pages. A registry address normally wins.
    # A "found" marked "preferred" follows the company's own current privacy instructions instead: its email or form
    # replaces the registry route, even if the registry still lists another address.
    # A registrant in "left_out" is not written to: it has closed, or its own pages show a business that does not trade people's data.
    def usable(brokers)
      fixes = corrections
      # An entry that lists no address keeps none: its registry names a page, and that page is the way in.
      dead, found = (fixes['dead'] || {}).keys.map(&:downcase), fixes['found'] || {}
      copies = Hash.new { |hash, key| hash[key] = [] }
      brokers.each { |k, b| copies[b['same_as']] << [k, b] if Util.present?(b['same_as']) }
      listed = lambda do |key|
        ([[key, brokers[key]]] + copies[key]).filter_map do |k, b|
          [k.split('-').first, b['email']] if Util.present?(b['email']) && !dead.include?(b['email'].downcase)
        end
      end
      out = {}
      brokers.each do |key, broker|
        next if Util.present?(broker['same_as']) || (fixes['left_out'] || {}).key?(key)

        out[key] = broker.reject { |k, _| k == 'same_as' }.to_h { |k, v| [k, k == 'email' && Util.present?(v) ? designated(listed.call(key)) : v] }
      end
      found.each do |key, fix|
        email, page = Addresses.clean_email(fix['email']), Addresses.web_address(fix['rights_url'])
        next unless out.key?(key) && (Util.blank?(out[key]['email']) || fix['preferred'] == true) && (Util.present?(email) || Util.present?(page)) && !dead.include?(email)

        out[key]['email'] = email if Util.present?(email) || fix['preferred'] == true
        out[key]['rights_url'] = page if Util.present?(page)
        out[key]['request_subject'] = Util.squash(Addresses.printable(fix['request_subject']))[0, 150] if Util.present?(email) && Util.present?(fix['request_subject'])
      end
      out
    end

    # Used by the scheduled GitHub Action: rebuild brokers.json from every source and say what changed.
    def write_list(file, files = nil)
      target = Pathname.new(file)
      old = target.exist? ? JSON.parse(File.read(target, encoding: 'UTF-8')) : {}
      new, problems = gather(old, files: files)
      raise Errors::Oops, 'No source could be reached and there is no earlier list. Nothing was written.' if new['brokers'].empty?

      before, after = usable(old['brokers'] || {}), usable(new['brokers'])
      added, gone = [[before, after], [after, before]].map do |a, b|
        b.keys.reject { |key| a.key?(key) }.map { |key| b[key]['name'] + (key.start_with?('app-') ? ' (a platform, not a broker)' : '') }.sort
      end
      # The same bytes on every system, so the file only changes when a registry does.
      File.open(target, 'wb') { |out| out.write(Util.to_json({ 'credit' => REGISTRY_CREDIT }.merge(new), sort: true) + "\n") }
      line = 'Broker list: ' + after.size.to_s + ' brokers'
      line += ', ' + added.size.to_s + ' new, ' + gone.size.to_s + ' gone' if added.any? || gone.any?
      { 'brokers' => after.size, 'with_email' => after.values.count { |b| Util.present?(b['email']) }, 'listed_twice' => new['brokers'].size - after.size,
        'new' => added, 'gone' => gone, 'problems' => problems, 'line' => line }
    end
  end
end
