# frozen_string_literal: true

require 'ipaddr'
require 'json'
require 'net/http'
require 'socket'
require 'uri'
require_relative 'addresses'
require_relative 'clock'
require_relative 'errors'
require_relative 'html'
require_relative 'records'
require_relative 'util'
require_relative 'version'

module FuckDataBrokers
  # What a broker's web form would take from you, read before you fill it in. Fills in nothing.
  module FormCheck
    # Companies that run privacy request forms for many brokers. A link in a broker's reply is kept, and a form page is
    # read, only when it is on the broker's own domain or on one of these. Anything else (a click tracker, a link
    # shortener, a stranger's site) is left alone.
    FORM_HOSTS = %w[onetrust.com dporganizer.com datagrail.io ketch.com transcend.io securiti.ai truyo.com osano.com trustarc.com].freeze
    GOOGLE_FORMS = %r{\Ahttps://docs\.google\.com/forms/}i
    GOOGLE_FORM_ID = %r{\Ahttps://docs\.google\.com/forms/d/(?:e/)?([A-Za-z0-9_-]{10,})}i

    # What a field asks for, read from its label. The first match wins, so "Email address" is an email, not an address.
    ASKS = [
      ['identity document', Util.re('\b(?:government|passport|driver.?s?.licen[cs]e|national.?id|identity (?:document|card|number)|photo id|id (?:card|document|file)|social security|ssn|uniqueid|sin|in?dentification)\b|nationalid')],
      ['photo of you', Util.re('\b(?:photo|photograph|selfie|picture|image of your face)\b')],
      ['date of birth', Util.re('\b(?:(?:date|year) of birth|birth ?(?:date|year)|birthday|dob)\b|dateofbirth')],
      ['email', Util.re('e-?mail')],
      ['phone number', Util.re('\b(?:phone|telephone|mobile|cell)\b|phonenumber')],
      ['postal code', Util.re('\b(?:zip|postal(?! address)|post ?code)\b')],
      ['street address', Util.re('\b(?:address|street)\b')],
      ['name', Util.re('\bname\b|firstname|lastname')],
      ['city', Util.re('\b(?:city|town|locality)\b')],
      ['region', Util.re('\b(?:(?<!please )state(?! (?:the|what|which|why|your|any))|province|region|territor(?:y|ies)|county)\b')], # "please state what..." is a verb
      ['country', Util.re('\bcountry\b')]
    ].freeze
    # What every letter already gives a broker. A form asking for anything else is asking for more than it needs to find you.
    LETTER_GIVES = %w[name email city region country].freeze
    FORM_CHOICES = %w[Multiselect Select TextBlock].freeze

    # A form page that could not be fetched, with the server's reason.
    class PageError < StandardError
      attr_reader :reason

      def initialize(reason)
        @reason = reason
        super
      end
    end

    module_function

    # What a question wants from you. A list to pick from only counts when it asks where you live, or for a document or photo.
    def asks_for(label, kind = '')
      text = Util.squash(label.to_s.downcase)
      what = ASKS.find { |_, pattern| text.match?(pattern) }&.first || ''
      return ['identity document', 'photo of you'].include?(what) ? what : 'file upload' if kind == 'File'

      !FORM_CHOICES.include?(kind) || ['identity document', 'photo of you', 'region', 'country'].include?(what) ? what : ''
    end

    def registered_domain(host)
      parts = host.to_s.downcase.gsub(/\A\.+|\.+\z/, '').split('.', -1)
      (parts.size > 2 && parts[-1].length == 2 && %w[co com org net gov ac].include?(parts[-2]) ? parts.last(3) : parts.last(2)).join('.')
    end

    # Which Google Form a link opens, or nothing.
    def google_form(url)
      found = url.to_s.strip.match(GOOGLE_FORM_ID)
      found ? found[1] : ''
    end

    # The broker's own domains: its mail domain and the sites in its record. A Google Form in its record does not make
    # all of google.com theirs.
    def their_domains(broker)
      sites = %w[website rights_url].map { |k| Addresses.web_address(broker[k]) }
      ([registered_domain(Addresses.email_domain(broker['email']))] +
        sites.reject { |site| site.match?(GOOGLE_FORMS) }.map { |site| registered_domain(Addresses.split_url(site)['hostname'] || '') }).uniq - ['']
    end

    # A form page we may read: https, and on the broker's own domain or a known privacy form service. Anyone can make
    # a Google Form, so one counts only when it is the very form the broker's record names, or the one `vouched` for:
    # where their own site sent us, or a form the person gave us to read themselves.
    def form_host_allowed(url, broker, vouched = '')
      url = url.to_s
      parsed = Addresses.split_url(url)
      host = (parsed['hostname'] || '').downcase
      # A browser reads "\" as "/", and what stands before "@" as a sign-in name: https://elsewhere.example\@broker.example/
      # opens elsewhere.example while its host reads as the broker's. Neither belongs in a form's address.
      return false if parsed['scheme'] != 'https' || host.empty? || url.include?('\\') || parsed['netloc'].include?('@') || url.match?(/[\x00-\x20\x7f]/)

      if url.match?(GOOGLE_FORMS)
        named = %w[rights_url website].map { |k| google_form(broker[k]) } + [google_form(vouched)]
        return !google_form(url).empty? && named.include?(google_form(url))
      end
      their_domains(broker).include?(registered_domain(host)) || FORM_HOSTS.any? { |h| host == h || host.end_with?('.' + h) }
    end

    LINK = %r{https://[^\s"<>'\])]+}

    # Google Forms a reply links to that are not the broker's own, as far as anyone can tell: set aside, and named.
    def strangers_forms(text, broker)
      found = Html.unescape(text.to_s).scan(LINK).map { |url| url.sub(/[.,;:!?]+\z/, '') }
      found.select { |url| url.match?(GOOGLE_FORMS) && !form_host_allowed(url, broker) }.uniq.sort
    end

    # The form a reply sends you to, if it names one we may read. A link carrying your email address or the request's
    # reference was made for you alone, so it is never kept: following it would tell them you read their mail.
    def form_link(text, broker, profile, ref = '')
      text = Html.unescape(text.to_s)
      mine = [profile['email'], profile['email2'], ref].select { |v| Util.present?(v) }.join(',').split(',').map { |v| v.strip.downcase }.reject(&:empty?)
      best, score = '', -1
      text.to_enum(:scan, LINK).each do
        found = Regexp.last_match
        url = found[0].sub(/[.,;:!?]+\z/, '')
        next if !form_host_allowed(url, broker) || mine.any? { |v| unquote(url).downcase.include?(v) }

        before = text[[0, found.begin(0) - 120].max...found.begin(0)].downcase
        points = 3 * (before.match?(/delet|eras/) ? 1 : 0) + ((before + url.downcase).match?(/form|portal|request|privacy/) ? 1 : 0) - (before.match?(/opt.?out|unsubscribe/) ? 1 : 0)
        best, score = url, points if points > score
      end
      best
    end

    # Percent-escapes decoded, as Python's urllib.parse.unquote does; a broken one is left as it is.
    def unquote(text)
      Util.text(text.b.gsub(/%([0-9A-Fa-f]{2})/n) { Regexp.last_match(1).hex.chr })
    end

    # Ranges that are not on the public internet, beyond the private, loopback and link-local ones.
    NOT_GLOBAL_V4 = %w[0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24
                       192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4 255.255.255.255/32].map { |block| IPAddr.new(block) }.freeze
    # Some special-purpose ranges count as global on older Pythons. None is needed for a website.
    NOT_GLOBAL_V6 = %w[2001::/23 2001:db8::/32 2002::/16 3fff::/20].map { |block| IPAddr.new(block) }.freeze
    UNICAST_V6 = IPAddr.new('2000::/3')
    NAT64 = IPAddr.new('64:ff9b::/96')

    # For mapped addresses and the standard NAT64 prefix, check the IPv4 destination too.
    def public_web_address(ip)
      if ip.ipv6?
        if ip.ipv4_mapped?
          ip = ip.native
        elsif NAT64.include?(ip)
          ip = IPAddr.new(ip.to_i & 0xFFFFFFFF, Socket::AF_INET)
        else
          return UNICAST_V6.include?(ip) && NOT_GLOBAL_V6.none? { |block| block.include?(ip) }
        end
      end
      NOT_GLOBAL_V4.none? { |block| block.include?(ip) }
    end

    # Use a form host only if every address it returns is on the public internet.
    def public_addresses(host, port)
      found = []
      Addrinfo.getaddrinfo(host, port, nil, :STREAM).each do |info|
        address = info.ip_address
        # An IPv6 scope can be in the address itself.
        if address.include?('%') || !public_web_address(IPAddr.new(address))
          raise SocketError, host + ' points to this computer, your own network or another address that is not a public website.'
        end

        found << address
      end
      raise SocketError, 'No address for ' + host if found.empty?

      found.uniq
    end

    PAGE_LIMIT = 8 * 1024 * 1024

    # One https request, made only to an address that was just checked, so a name cannot give one answer to the check
    # and another to the connection.
    def public_get(url, headers)
      uri = URI(url)
      # The proxy would look up the name again. Never let it choose another address or bypass it.
      raise SocketError, 'Cannot verify the website address through an HTTPS proxy.' if uri.find_proxy

      problem = SocketError.new('No address for ' + uri.host.to_s)
      public_addresses(uri.host, uri.port).each do |ip|
        http = Net::HTTP.new(uri.host, uri.port, nil)
        http.ipaddr = ip
        http.use_ssl = true
        http.open_timeout = http.read_timeout = 30
        begin
          return http.start do |connection|
            body = +''.b
            response = connection.request(Net::HTTP::Get.new(uri, headers)) do |answer|
              answer.read_body { |chunk| body << chunk if body.bytesize <= PAGE_LIMIT }
            end
            [response, body]
          end
        rescue SystemCallError, Net::OpenTimeout => e
          problem = e
        end
      end
      raise problem
    end

    # Where a redirect from `url` leads. Every hop of a redirect is checked before it is asked for, not only the page it
    # ends on: one that leaves the broker's own https site and the form services is refused, and no request reaches it.
    def redirect_hop(url, location, broker)
      following = URI.join(url, location).to_s
      sent_by_them = their_domains(broker).include?(registered_domain(Addresses.split_url(url)['hostname'] || '')) # their own site vouches for a Google Form
      unless form_host_allowed(following, broker, sent_by_them ? following : '')
        where = Addresses.split_url(following)
        raise Errors::Oops, 'Their page sent me on to ' + where['scheme'].to_s + '://' + (where['hostname'] || '') + ', which is not ' + broker['name'] + '\'s own https site or a privacy form service, so I stopped.'
      end
      following
    end

    # Fetch one form page, the way a browser asks for it, but with no cookies and nothing about you. A redirect is
    # followed only while every hop stays on the broker's domain or the form services.
    def read_page(url, broker, vouched = '')
      unless form_host_allowed(url, broker, vouched)
        raise Errors::Oops, 'That page is not on ' + broker['name'] + '\'s own website or a privacy form service, so it is not read.'
      end

      headers = { 'User-Agent' => 'fuck_data_brokers/' + VERSION + ' (reads what a privacy form asks for)', 'Accept' => 'text/html,*/*' }
      10.downto(0) do |left|
        response, body = public_get(url, headers)
        if response.is_a?(Net::HTTPRedirection) && response['Location'] && [301, 302, 303, 307, 308].include?(response.code.to_i)
          raise PageError, 'The HTTP server returned a redirect error that would lead to an infinite loop.' if left.zero?

          url = redirect_hop(url, response['Location'], broker)
          next
        end
        raise PageError, response.message.to_s unless response.is_a?(Net::HTTPSuccess)

        return Util.text(body[0, PAGE_LIMIT])
      end
    end

    # OneTrust forms carry their whole setup in the page: every question, whether it is required, the rules that show
    # it, and the checks after you submit.
    def onetrust_fields(page)
      found = page.match(%r{<script id="dsar-components-state" type="application/json">(.*?)</script>}m)
      return nil unless found

      raw = found[1]
      [['&q;', '"'], ['&s;', "'"], ['&l;', '<'], ['&g;', '>'], ['&a;', '&']].each { |coded, plain| raw = raw.gsub(coded, plain) }
      state = JSON.parse(raw)
      raise TypeError unless state.is_a?(Hash)

      body = state.find { |k, v| k.include?('/webform/') && v.is_a?(Hash) }&.last&.fetch('body', nil)
      return nil unless body.is_a?(Hash)

      t = ->(value) { Util.present?(value) }
      # As the page has it: a key left out takes the default, but one that is there and null is a page shaped unlike
      # OneTrust's, and fails, so the form is called unknown.
      get = ->(hash, key, default) { hash.fetch(key, default) }
      translations = get.call(body, 'formTranslations', {})
      words = %w[en-us en].map { |code| translations.fetch(code, nil) }.find { |value| t.call(value) } || {}
      deletion = get.call(body, 'requestTypes', []).select { |type| t.call(type['isSelected']) && words.fetch(type.fetch('fieldName'), '').to_s.match?(/delet|eras/i) }
                                                 .map { |type| type.fetch('fieldName') }
      fields = []
      get.call(body, 'formFields', []).each do |field|
        next if !t.call(field['isSelected']) || t.call(field['isHidden']) || field['inputType'] == 'TextBlock'

        required = t.call(field['isRequired']) ? 'yes' : 'no'
        if required == 'yes' && t.call(field['hasVisibilityRule'])
          rules = (field['visibilityRules'] || {})['rules'] || []
          conditions = rules.flat_map { |rule| get.call(rule, 'ruleConditions', []) }
          if rules.any? && conditions.all? { |c| c['selectedField'] == 'requestTypes' } && rules.all? { |rule| get.call(rule, 'actions', []).all? { |a| a['action'] == 'SHOW_QUESTION' } }
            next unless conditions.any? { |c| get.call(c, 'ruleSubConditions', []).any? { |s| deletion.include?(s['valueToCompareWith']) } } # shown only for other kinds of request, never for a deletion
          else
            required = 'sometimes'
          end
        end
        fields << { 'label' => Addresses.printable(Util.pick(words[field['fieldKey']], field['fieldKey']))[0, 120], 'type' => field.fetch('inputType', ''), 'required' => required }
      end
      checks = body['idVerification'] || {}
      if get.call(body, 'formSettingInputs', []).any? { |s| s['fieldName'] == 'AttachmentSubmission' && t.call(s['value']) }
        fields << { 'label' => 'Attach a file', 'type' => 'File', 'required' => 'no' }
      end
      { 'made_with' => 'OneTrust', 'fields' => fields, 'email_check' => t.call(checks['EmailVerification']), 'phone_check' => t.call(checks['EnablePhoneNumberVerification']),
        'id_check' => t.call(checks['IdVerificationEnabled']) && !(checks['DefaultIdVerification'] || []).include?('NoVerificationApplied') }
    end

    # A Google Form lists its questions in the page. Questions after the first section may be skipped, depending on
    # the answers, so there they count as asked only sometimes.
    def google_form_fields(page)
      found = page.match(%r{FB_PUBLIC_LOAD_DATA_\s*=\s*(\[.*?\]);\s*</script>}m)
      return nil unless found

      fields, section = [], 0
      (JSON.parse(found[1]).fetch(1).fetch(1) || []).each do |item|
        section += 1 if item.fetch(3) == 8
        next if [6, 8, 11, 12].include?(item[3]) || item.size < 5 || Util.blank?(item[4])

        required = item[4].fetch(0).size > 2 ? Util.present?(item[4][0][2]) : false
        type = if item[3] == 13 then 'File'
               elsif [2, 3, 4, 5, 7].include?(item[3]) then 'Select'
               else 'Text'
               end
        fields << { 'label' => Util.squash(Addresses.printable(item[1] || ''))[0, 120], 'type' => type,
                    'required' => required ? (section.positive? ? 'sometimes' : 'yes') : 'no' }
      end
      { 'made_with' => 'Google Forms', 'fields' => fields, 'email_check' => false, 'phone_check' => false, 'id_check' => false }
    end

    # The questions of a plain web form: each input, box and list, its label, and whether it must be filled.
    class FormReader
      attr_reader :labels, :controls, :musts, :searches

      def initialize
        @labels, @controls, @label, @waiting, @form, @musts, @searches = {}, [], nil, '', 0, {}, []
      end

      def feed(page)
        Html.parse(page, start: method(:start_tag), data: method(:data), finish: method(:end_tag))
      end

      def start_tag(tag, attrs)
        a = attrs.to_h { |k, v| [k, v || ''] }
        kind = a.fetch('type', '').downcase
        if tag == 'form'
          @form, @waiting = @form + 1, ''
          if %w[action role id class].map { |k| a.fetch(k, '') }.join(' ').match?(/(?<![a-z])search/i) # not "research"
            @searches << @form
          end
        elsif tag == 'label'
          @label = { 'for' => a.fetch('for', ''), 'text' => [], 'controls' => [] }
        elsif tag == 'span' && Util.words(a.fetch('class', '').downcase).include?('required') && @label
          @label['text'] << '*'
        elsif tag == 'input' && kind == 'hidden' && a.fetch('name', '').downcase == 'required'
          # Mail-a-form scripts list the fields that must be filled in a hidden box.
          (@musts[@form] ||= []).concat(a.fetch('value', '').split(',').map { |n| n.strip.downcase }.reject(&:empty?))
        elsif %w[input select textarea].include?(tag) && !%w[hidden submit button reset image search].include?(kind)
          control = a.merge('tag' => tag, 'form' => @form, 'label' => '')
          if @label
            @label['controls'] << control
          elsif !%w[radio checkbox].include?(kind)
            control['label'] = @waiting # <label>Name</label><input>: the label just before it, if any
          end
          @waiting = ''
          @controls << control
        end
      end

      def data(text)
        @label['text'] << text if @label
      end

      def end_tag(tag)
        return unless tag == 'label' && @label

        text = Util.squash(@label['text'].join)
        if Util.present?(@label['for'])
          @labels[@label['for']] = text
        elsif @label['controls'].any?
          @label['controls'].each { |control| control['label'] = text }
        else
          @waiting = text
        end
        @label = nil
      end
    end

    # A field's name as the site knows it; some hide it in base64 to put off robots.
    def field_name(name)
      return name unless name.match?(%r{\A(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?\z})

      plain = name.unpack1('m0')
      plain.ascii_only? && plain.match?(/\A[A-Za-z][A-Za-z0-9_]*\z/) ? plain : name
    rescue ArgumentError
      name
    end

    def html_form_fields(page)
      reader = FormReader.new
      reader.feed(page)
      forms = {}
      reader.controls.each do |control|
        next if %w[radio checkbox].include?(control.fetch('type', '').downcase) || reader.searches.include?(control['form'])

        label = [reader.labels[control.fetch('id', '')], control['label'], control['aria-label'], control['placeholder'], ''].find { |v| Util.present?(v) } || ''
        (forms[control['form']] ||= []) << [label, control]
      end
      forms.to_a.each do |number, controls|
        labels = controls.map(&:first).select { |label| Util.present?(label) }
        forms.delete(number) if labels.any? && labels.all? { |label| label.match?(/\bsearch\b|what can we help you find/i) } # the site's search box is not a privacy form
      end
      return nil if forms.empty?

      # The privacy form is the one with the most labelled questions, not the site's search box.
      number, controls = forms.max_by.with_index { |(_, items), index| [items.count { |label, _| Util.present?(label) }, items.size, -index] }
      labelled = controls.any? { |label, _| Util.present?(label) }
      musts, fields, seen = reader.musts.fetch(number, []), [], []
      controls.each do |label, control|
        marked = control.key?('required') || Util.words(control.fetch('class', '').downcase).include?('required') || control['aria-required'] == 'true' ||
                 musts.include?(field_name(control.fetch('name', '')).downcase)
        next if labelled && Util.blank?(label) && !marked # a box nobody can see the question for, and nobody must fill, is a trap for robots

        label = Util.pick(label, control.fetch('name', ''))
        name = Util.pick(control['name'], label)
        next if Util.blank?(label) || seen.include?(name)

        seen << name
        required = marked || label.include?('*') || label.downcase.include?('(required)')
        fields << { 'label' => Addresses.printable(label.gsub(/\(required\)/i, '').delete('*')).strip[0, 120],
                    'type' => control.fetch('type', '').downcase == 'file' ? 'File' : 'Text', 'required' => required ? 'yes' : 'no' }
      end
      fields.any? ? { 'made_with' => 'a plain web form', 'fields' => fields, 'email_check' => false, 'phone_check' => false, 'id_check' => false } : nil
    end

    # Read their form and say what it would take from you, compared with what your letter already gave them.
    # Nothing is filled in or sent; the page is only read.
    def check_form(url, broker, read = nil)
      page = (read || method(:read_page)).call(url, broker)
      form = begin
        onetrust_fields(page) || google_form_fields(page) || html_form_fields(page)
      rescue IndexError, KeyError, TypeError, NoMethodError, ArgumentError, JSON::ParserError, JSON::NestingError, SystemStackError # a page shaped unlike any we know is unknown, not a crash
        nil
      end
      unless form
        return { 'url' => url, 'made_with' => 'unknown', 'fields' => [], 'needs' => [], 'may_need' => [], 'optional' => [], 'checked' => Clock.day(Clock.now),
                 'meaning' => 'Their form is built by scripts as it opens, so its questions cannot be read from here. Open it and look before you type anything.' }
      end

      form['fields'].each do |field|
        field['asks'] = asks_for(field['label'], field['type'])
        if field['required'] == 'yes' && field['label'].match?(/\bagent\b|authori[sz]|on (?:someone|somebody)(?: else)?.s behalf|behalf of/i)
          field['required'] = 'sometimes' # asked of someone acting for you, not of you
        end
      end
      beyond = ->(level) { form['fields'].select { |f| f['required'] == level && Util.present?(f['asks']) && !LETTER_GIVES.include?(f['asks']) }.map { |f| f['asks'] }.uniq.sort }
      needs = beyond.call('yes')
      may_need = beyond.call('sometimes') - needs
      optional = beyond.call('no').reject { |a| (needs + may_need).include?(a) }
      needs = (needs | ['identity document']).sort if form['id_check']
      words = ['Made with ' + form['made_with'] + '.']
      if needs.any?
        words << 'It insists on: ' + needs.join(', ') + '.'
        words << 'Close the form and run "noid" with its reference.' if needs.include?('identity document') || needs.include?('photo of you')
      else
        words << 'It needs nothing your letter did not already give them.'
      end
      words << 'Depending on your answers it may also ask for: ' + may_need.join(', ') + '.' if may_need.any?
      words << 'Leave these empty, they are optional: ' + optional.join(', ') + '.' if optional.any?
      words << 'It sends a link to your email to confirm.' if form['email_check']
      words << 'It wants to confirm your phone number.' if form['phone_check']
      { 'url' => url, 'made_with' => form['made_with'], 'fields' => form['fields'], 'needs' => needs, 'may_need' => may_need, 'optional' => optional,
        'email_check' => form['email_check'], 'phone_check' => form['phone_check'], 'checked' => Clock.day(Clock.now), 'meaning' => words.join(' ') }
    end

    # The form for this request: the one their reply named, or their privacy page.
    def request_form(state, request)
      Util.pick(request['form_url'], Addresses.form_url(state['brokers'][request['broker']]))
    end

    # Read the form for a request (or another page of the same broker's that you give) and keep what it asks for with the request.
    def form_check(state, ref, url = '')
      request = state['requests'][ref.to_s.strip]
      raise Errors::Oops, 'No request with reference ' + ref.to_s + '.' unless request

      broker = state['brokers'][request['broker']]
      given = url.to_s.strip # a Google Form the person gives is read for them; reading it does not make it the broker's
      url = Util.pick(given, request_form(state, request))
      raise Errors::Oops, broker['name'] + ' has no form page on record. Give its address.' if Util.blank?(url)

      begin
        found = check_form(url, broker, ->(page, whose) { read_page(page, whose, given) })
      rescue PageError, SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError, URI::Error => e
        reason = e.respond_to?(:reason) ? e.reason : e.message
        reason = e.class.name if reason.to_s.empty?
        raise Errors::Oops, 'Their form could not be read: ' + reason.to_s[0, 160] + '. If it also fails for you, run "formproblem ' + request['ref'] + ' broken".'
      end
      if found['needs'].any? && (['identity document', 'photo of you'] & found['needs']).empty?
        found['meaning'] += ' To decline the extra details, run "formproblem ' + request['ref'] + ' details".'
      end
      if url.match?(GOOGLE_FORMS) && !form_host_allowed(url, broker)
        found['meaning'] = 'This Google Form is not the one in ' + broker['name'] + '\'s record, and anyone can make one: fill it in only if you know it is theirs. ' + found['meaning']
      end
      request['form_check'] = %w[url made_with needs may_need optional checked meaning].to_h { |k| [k, found[k]] }
      Records.log(request, 'Form read: ' + Util.pick(found['needs'].join(', '), 'nothing') + ' beyond what the letter gave.')
      { 'ref' => request['ref'], 'broker' => broker['name'] }.merge(found)
    end
  end
end
