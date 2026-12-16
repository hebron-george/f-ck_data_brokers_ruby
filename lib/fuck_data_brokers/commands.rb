# frozen_string_literal: true

require 'digest'
require 'json'
require 'net/http'
require 'openssl'
require 'pathname'
require_relative 'addresses'
require_relative 'cloudmail'
require_relative 'errors'
require_relative 'formcheck'
require_relative 'inbound'
require_relative 'laws'
require_relative 'mailsettings'
require_relative 'outbound'
require_relative 'pages'
require_relative 'person'
require_relative 'prompts'
require_relative 'records'
require_relative 'registry'
require_relative 'replies'
require_relative 'roster'
require_relative 'storage'
require_relative 'tracker'
require_relative 'version'

module FuckDataBrokers
  # What each menu item and command does when a person runs it.
  module Commands
    module_function

    # A whole number with commas between the thousands, as Python's format(n, ',') writes it.
    def thousands(number)
      number.to_i.to_s.reverse.scan(/\d{1,3}/).join(',').reverse.then { |text| number.to_i.negative? ? '-' + text : text }
    end

    def pick_place(default)
      keys = Laws::PLACES.keys
      puts 'Which location should the tool use for your request? Choose Anywhere else for a general privacy-policy request.'
      keys.each_with_index do |key, number|
        label, law = Laws::PLACES[key]
        puts '   ' + (number + 1).to_s + '. ' + label + (Laws.applicable(law) == 'policy' && key != 'other' ? ' (privacy policy)' : '')
      end
      loop do
        answer = Prompts.ask('Pick a number', (keys.include?(default) ? keys.index(default) + 1 : keys.size).to_s).downcase
        return answer if ['/back', '/forward'].include?(answer)

        number = Prompts.menu_number(answer, keys.size)
        return keys[number - 1] if number && number.positive?

        found = keys.find { |key| [key, Laws::PLACES[key][0].downcase].include?(answer) }
        return found if found

        puts 'Pick one number from the list. If you move around, pick where you live most of the year. Not sure? Pick ' + keys.size.to_s + '.'
      end
    end

    def region_prompt(country)
      country = Util.squash(country.to_s.downcase(:fold).delete('.'))
      if ['uk', 'gb', 'gbr', 'united kingdom', 'great britain', 'england', 'scotland', 'wales', 'northern ireland',
          'united kingdom of great britain and northern ireland'].include?(country)
        return 'County or local area'
      end
      return 'State or territory' if ['us', 'usa', 'united states', 'united states of america', 'au', 'aus', 'australia'].include?(country)
      return 'Province or territory' if %w[ca can canada].include?(country)
      return 'Prefecture' if %w[jp jpn japan 日本].include?(country)

      'County, province, state or other region'
    end

    def do_setup(state, mail = nil, remember = false)
      raise Errors::Oops, 'Use --remember with setup --mail and a provider.' if remember && [nil, 'clear'].include?(mail)

      configure = CloudMail::PROVIDERS.key?(mail) ? CloudMail.method(:configure) : MailSettings.method(:configure)
      return configure.call(state['profile'], mail, remember) if mail && (Util.present?(state['profile']) || mail == 'clear')

      old = (state['profile'] || {}).dup
      puts "\nWhose details should the brokers remove? Your answers are saved on this computer."
      puts 'When you send a request, the broker receives the details in that letter.'
      puts 'Enter to continue | Ctrl+Q to quit'
      puts 'Location details are optional. Leave them blank if they do not apply, or type - to clear a saved value.'
      fields = [['name', 'Your full legal name'], ['email', 'Your email address (brokers reply here)'],
                ['email2', 'Other emails brokers may have, separated by commas (optional; - to clear)'],
                ['reply_only', 'Is your first address new, made only for these requests? Then letters give brokers only the other one (y/n)'],
                ['alias_domain', 'Your own catch-all domain, to give each broker its own address (optional; - to clear)'],
                ['country', 'Country or territory (optional)'], ['city', 'Town, city, village or other locality (optional)'],
                ['region', ''], ['place', '']]
      index, back = 0, false
      loop do
        field, label = fields[index]
        if field == 'reply_only' && old.fetch('email2', '').strip.empty?
          old['reply_only'] = false # only one address: brokers are given it whatever it is
          index += back ? -1 : 1
          next
        end
        back = false
        puts '/back for the previous field | /forward to keep an answer' if index == 1
        label = region_prompt(old.fetch('country', '')) + ' (optional)' if field == 'region'
        default = field == 'reply_only' ? (old[field] == true ? 'y' : 'n') : old.fetch(field, '')
        answer = field == 'place' ? pick_place(default) : Prompts.ask(label, default)
        if answer.downcase == '/back'
          puts 'This is the first field.' if index.zero?
          index, back = [0, index - 1].max, true
          next
        end
        if answer.downcase == '/forward'
          unless old.key?(field)
            puts 'Answer this field first, or press Enter to leave an optional field blank.'
            next
          end
        elsif field == 'reply_only'
          # Kept as a real yes or no, so a "n" kept with Enter when setup asks again stays no.
          unless %w[y yes n no].include?(answer.strip.downcase)
            puts 'Answer y or n.'
            next
          end
          old[field] = %w[y yes].include?(answer.strip.downcase)
        else
          old[field] = %w[city region country email2 alias_domain].include?(field) && answer == '-' ? '' : answer
        end
        index += 1
        next if index < fields.size

        index = 0
        begin
          Person.set_profile(state, old['name'], old['email'], old['city'], old['region'], old['country'], old['place'], old['email2'].strip == '-' ? '' : old['email2'],
                             old['reply_only'] == true, old.fetch('alias_domain', ''))
          break
        rescue Errors::Oops => e
          puts "\n" + e.message + " Try again; press Enter to keep an answer.\n\n"
        end
      end
      saved, known = state['profile'], Person.lookup_emails(state['profile'])
      extra = if Util.present?(saved['alias_domain'])
                "\nEach broker is written from an address of its own at " + saved['alias_domain'] + ', which it is asked not to add to your records. Letters give brokers ' +
                  known.join(', ') + ' to find you by.'
              elsif saved['reply_only']
                "\nLetters give brokers only " + known.join(', ') + ' to find you by, and are sent from ' + saved['email'] + ', which they are asked not to add to your records.'
              elsif saved.key?('email2')
                known.size == 2 ? "\nLetters will list both email addresses so brokers can find either one." : "\nLetters will list all " + known.size.to_s + ' email addresses so brokers can find any of them.'
              else
                ''
              end
      puts 'Saved. No street address, no birthday, no ID. They get the minimum.' + extra
      rewritten = Tracker.redraft(state)
      puts rewritten.size.to_s + ' letter' + (rewritten.size == 1 ? '' : 's') + ' not sent yet now carry these details.' if rewritten.any?
      puts "\n" + Person::DROP_TIP if old['place'] == 'california'
      configure.call(saved, mail, remember) if mail
    end

    def do_import(state)
      puts "\nLoading brokers and platforms from public registries and reviewed sources..."
      result = Roster.load_brokers(state)
      puts 'Loaded ' + thousands(result['in_registry']) + ' entries from ' + result['from'].to_s + '.'
      puts 'New to your list: ' + thousands(result['new']) + ' | With an email address: ' + thousands(result['with_email']) + ' | Removed: ' + thousands(result['dropped'])
      puts Registry::REGISTRY_CREDIT
    end

    BROKER_REGIONS = {
      'Africa' => %w[south_africa],
      'Asia' => %w[india israel japan turkey south_korea singapore hong_kong taiwan], # Türkiye with Israel under Western Asia, as the UN M49 regions place them
      'Europe' => %w[eu uk switzerland albania bosnia_herzegovina kosovo montenegro north_macedonia serbia ukraine moldova],
      'North America' => Laws::US_PLACES.to_a + %w[quebec canada_other mexico costa_rica el_salvador nicaragua panama dominican_republic jamaica barbados bahamas
                                                   belize guatemala honduras trinidad_tobago],
      'Oceania' => %w[australia new_zealand],
      'South America' => %w[argentina brazil chile colombia ecuador peru uruguay guyana suriname paraguay]
    }.freeze

    def browse_brokers(state)
      options = BROKER_REGIONS.keys + ['Region unspecified', 'All brokers']
      puts "\nChoose a region"
      options.each_with_index { |label, number| puts '  ' + (number + 1).to_s + '. ' + label }
      puts '  0. Back to menu'
      number = 0
      loop do
        answer = Prompts.ask('Region').strip.downcase
        return if %w[0 b back].include?(answer)

        number = answer.length == 1 && Util.decimal?(answer) ? Util.digit_value(answer) : 0
        break if number.between?(1, options.size)

        puts 'Choose a region number, or 0 to go back.'
      end
      label = options[number - 1]
      Roster.load_brokers(state)
      known_places = BROKER_REGIONS.values.flatten
      matches = state['brokers'].filter_map do |key, broker|
        next if key.start_with?('app-') || Util.present?(broker['same_as'])

        places = broker['only'] || []
        broker if label == 'All brokers' || (places & BROKER_REGIONS.fetch(label, [])).any? || (label == 'Region unspecified' && (places & known_places).empty?)
      end
      puts "\n" + label + ' (' + matches.size.to_s + ' brokers)'
      Util.stable_sort(matches) { |b| b['name'].downcase(:fold) }.each_with_index do |broker, n|
        contact = Util.pick(broker['email'], Addresses.form_url(broker))
        puts '  ' + (n + 1).to_s + '. ' + broker['name'] + (Util.present?(contact) ? ' | ' + contact : '')
      end
      puts 'Based on recorded coverage. Brokers without a known region are under Region unspecified.' if BROKER_REGIONS.key?(label)
    end

    def forms_hint(state)
      count = state['requests'].values.count { |r| Records.form_waiting(r) }
      puts 'Forms waiting for you: ' + count.to_s + '. Run "forms --limit 0" to see them. After submitting each one, run "sent REF" with its reference.' if count.positive?
    end

    # The app-* platforms a search named but that were left out because app-* platforms are off.
    def skipped_apps_note(state, match, &wanted)
      want = match.to_s.strip.downcase
      return unless !want.empty? && Roster.apps_avoided(state)

      skipped = Util.stable_sort(state['brokers'].to_a) { |(_, b)| b['name'].downcase }
                    .select { |k, b| Roster.app?(k) && Util.blank?(b['same_as']) && wanted.call(b) && b['name'].downcase.include?(want) }.map { |_, b| b['name'] }
      return if skipped.empty?

      puts 'Skipped app-* platform' + (skipped.size == 1 ? '' : 's') + ' (app-* platforms are turned off; run "apps on" to allow named ones): ' +
           skipped.first(5).join(', ') + (skipped.size > 5 ? ' ... and ' + (skipped.size - 5).to_s + ' more' : '') + '.'
    end

    def do_letters(state, limit = 20, match = nil, everything = false)
      if Person.need_profile(state) && state['brokers'].empty? # no list yet (the region menu can be left without one): get it now
        puts "\nGetting the list of data brokers first..."
        Roster.load_brokers(state)
      end
      match = Prompts.ask("\nWrite to every broker, or only names containing a word? (Enter for every broker)") if match.nil?
      made = Tracker.prepare(state, limit, match, everything: everything)
      if everything && made.any?
        puts "\nYou asked for everything. A platform that gets one of these letters is asked to close your account and delete all of it. Download your data first: run \"apps\"."
      end
      if made.empty?
        puts "\nNo new letters to write" + (Util.present?(match) ? ' for this filter' : '') + '. Run "list" to see existing requests or "forms" for brokers without email.'
        forms_hint(state)
        skipped_apps_note(state, match) { |b| Util.present?(b['email']) }
        return
      end
      if state['profile']['reply_only']
        puts "\nEach letter lists your name, lookup addresses and any location details you supplied."
      else
        puts "\nEach letter includes your name and email address, plus any second email, locality, region and country or territory you supplied."
      end
      puts "\nWrote " + made.size.to_s + ' letters. Drafts are in ' + Storage.home.join('outbox').to_s + "\n\n"
      made.first(5).each do |request|
        broker = state['brokers'][request['broker']]
        puts '  ' + request['ref'] + '  ' + broker['name'] + '  <' + broker['email'] + '>'
      end
      puts '  ... and ' + (made.size - 5).to_s + ' more.' if made.size > 5
      if Util.present?(state['simplelogin'])
        puts "\nReview the letters here, then run \"send\" to use SimpleLogin. Opening a draft manually bypasses your alias.\n  " + Pages.write_send_page(state)
        return
      end
      if Util.present?(MailSettings.load)
        puts "\nReview the letters here, then run \"send\" with your saved mail settings.\n  " + Pages.write_send_page(state)
        return
      end
      puts "\nSending costs nothing. Use the free mailbox you already have. Two ways:"
      puts '  1. Open this page and click one button per letter, then run "sent all" (in the menu: "' + Pages::MENU_SEND + '", then yes):'
      puts '       ' + Pages.write_send_page(state)
      puts '  2. Or run "send" and let this tool send them all. ' + Outbound::SMTP_HELP
      puts "\nTip: a separate free address just for this keeps their replies out of your real inbox."
    end

    def do_forms(state, limit = 10, match = '')
      Tracker.prepare_forms(state, limit, match)
      waiting = state['requests'].values.select { |r| Records.form_waiting(r) }
      if waiting.empty?
        puts "\nNo form-only brokers" + (Util.present?(match) ? ' matching "' + match + '"' : '') + ' waiting. Either you did them all, or run "brokers" first.'
        skipped_apps_note(state, match) { |b| Util.blank?(b['email']) && Util.present?(Addresses.form_url(b)) }
        return
      end
      puts "\n" + waiting.size.to_s + ' brokers insist on their own form. Of course they do.'
      puts "Open this page. It has each form and your details ready to paste:\n  " + Pages.write_forms_page(state)
      puts 'You press submit and you do the CAPTCHA. Then run "sent" with the references you finished (in the menu: "' + Pages::MENU_SEND + '", then yes).'
      puts 'If a form demands a photo of your ID, close the tab and run "noid" with its reference. The request carries on without it.'
      puts 'If the form fails, run "formproblem REF broken". To decline other required personal details, run "formproblem REF details".'
    end

    def mail_password(profile, protocol)
      saved = MailSettings.password(profile, protocol)
      Util.present?(saved) ? saved : Prompts.read_prompt('App password for ' + profile['email'] + ' (not saved): ', secret: true)
    end

    def do_send(state, limit = 20)
      profile = Person.need_profile(state)
      done = if Tracker.send_queue(state, limit).empty?
               []
             elsif CloudMail::PROVIDERS.key?(MailSettings.load(profile)['transport'])
               Tracker.send_all(state, limit, interactive: true)
             else
               if Util.blank?(Outbound.smtp_host(Person.need_profile(state))) # a provider it does not know (issue #44): ask, the way it asks for the password
                 host = Prompts.ask('Sending (SMTP) server (host or host:port) for ' + Addresses.email_domain(state['profile']['email']) + ', from your provider\'s help pages (Enter if you do not know it)')
                 unless host.empty? # never guessed; kept for this run only, so "inbox" in the same session finds it too
                   MailSettings.endpoint(state['profile'], 'SMTP', nil, ENV.to_h.merge('FDB_SMTP_HOST' => host))
                   ENV['FDB_SMTP_HOST'] = host
                 end
               end
               Outbound.check_sign_in(state['profile'])
               password = Util.present?(Outbound.smtp_host(state['profile'])) ? mail_password(state['profile'], 'SMTP') : nil
               Tracker.send_all(state, limit, password)
             end
      if done.any?
        puts 'Sent: ' + done.join(', ') + "\nThe clock is running. They hate that."
      else
        puts limit <= 0 ? 'No email to send with this limit.' : 'No email is waiting for automatic sending.'
        forms_hint(state)
      end
      held = Tracker.held(state)
      puts "\nNot sent: " + held.values.uniq.sort.join(', ') + '. ' + Tracker::HELD + "\n  " + Pages.write_send_page(state) if held.any?
    end

    # The menu's send step. The free way is the send page's buttons, and the menu had no way to say they were used: a
    # letter sent from the page stayed a draft, nothing chased it, and the broker's reply to it was refused (issue #96).
    def send_menu(state)
      if Records.unsent(state).any? || state['requests'].values.any? { |r| Records.form_waiting(r) }
        question = Util.present?(state['simplelogin']) ? 'Did you already send letters or submit forms yourself?' : 'Did you send them yourself, with the buttons on your send page or forms page?'
        if %w[y yes].include?(Prompts.ask("\n" + question + ' (y/N)').downcase)
          refs = Util.words(Prompts.ask('Which ones? Their references, with spaces between them (Enter for every letter on your send page)'))
          marked = Tracker.record_sent(state, refs.empty? ? ['all'] : refs)
          puts 'Marked as sent: ' + (marked.empty? ? 'nothing' : marked.join(', ')) + "\nThe clock is running. They hate that."
          return
        end
      end
      do_send(state)
    end

    # A pasted reply, up to a line holding only a dot or the end of the input.
    def pasted_reply(input = $stdin)
      text = +''
      while (line = input.gets)
        break if line.strip == '.'

        text << line
      end
      text
    end

    def do_reply(state, ref = nil, file = nil)
      if Util.present?(ref) && Util.blank?(file) && !ref.match?(/\Areq-[0-9a-f]{8}\z/) && File.file?(ref)
        ref, file = nil, ref # they gave the file and left the reference to be found in it
      end
      if Util.present?(file)
        text = File.binread(file).force_encoding(Encoding::UTF_8).scrub('�')
      else
        puts 'Paste the reply. Finish with a line containing only a dot.'
        text = pasted_reply
      end
      if Util.blank?(ref) && replies_blank_ref?(state, text)
        maybe = Replies.maybe_refs(state, text) # issue 115: the broker rewrote the subject line and the reference went with it
        if maybe.any?
          puts "\nThere is no reference in it, but it names a company you wrote to. It may answer:\n" +
               maybe.each_with_index.map { |key, n| '  ' + (n + 1).to_s + '. ' + Replies.about(state, key) + "\n" }.join
        end
        answer = Prompts.ask(maybe.any? ? 'Which request is this about? Type its number, or the req-... reference' :
                             'Which request is this about (the req-... reference in the subject line; "find" with the company\'s name shows it)')
        number = Prompts.menu_number(answer, maybe.size)
        ref = number && number.positive? ? maybe[number - 1] : answer
      end
      result = Replies.read_reply(state, ref, text)
      puts "\n" + result['broker'] + ': ' + result['meaning']
      answer = result['answer']
      return unless answer

      if Util.present?(answer['to']) && Util.present?(state['simplelogin'])
        puts "\nReview your answer here, then run \"send\" to use SimpleLogin.\n  " + Pages.write_send_page(state)
      elsif Util.present?(answer['to'])
        puts "\nYour answer is written. Reply to their email with this text. It is also on your send page:\n  " + Pages.write_send_page(state) + "\n\n" + answer['body']
      else
        puts "\nYour answer is written. Reply to their email with this text:\n\n" + answer['body']
      end
    end

    def replies_blank_ref?(state, text)
      Replies.find_ref(state, text).empty? && !text.strip.empty?
    end

    def do_chase(state)
      out = Tracker.chase(state)
      puts "\nNobody to chase today. Come back when they are late. They will be late." if out['reminders'].empty? && out['complaints'].empty?
      print out['reminders'].map { |item| "\nReminder for " + item['broker'] + (Util.present?(item['form']) ? " placed on your forms page.\n" : " written.\n") }.join
      puts "\nReview your reminders here, then run \"send\".\n  " + Pages.write_send_page(state) if out['reminders'].any? { |item| Util.present?(item['to']) }
      if out['reminders'].any? { |item| Util.present?(item['form']) }
        puts "\nSubmit the form reminders from your forms page, then run \"sent\" with their references:\n  " + Pages.write_forms_page(state)
      end
      out['complaints'].each do |item|
        puts "\n" + item['broker'] + ' ' + item['why'] + ".\nComplain to " + item['regulator'] + '. ' + item['how'] + "\nInclude: " + item['include']
      end
    end

    # Whether any of these results wrote an answer that goes to an address (an answer without "to" counts too).
    def answers_to_send(found)
      found.any? { |item| item['answer'] && (!item['answer'].key?('to') || Util.present?(item['answer']['to'])) }
    end

    def do_inbox(state)
      missing = []
      found = if CloudMail::PROVIDERS.key?(MailSettings.load(Person.need_profile(state))['transport'])
                Inbound.inbox(state, missing: missing, interactive: true)
              else
                Inbound.imap_host(state['profile'])
                Inbound.inbox(state, mail_password(state['profile'], 'IMAP'), missing: missing)
              end
      puts found.empty? ? 'No new replies.' : found.map { |item| item['broker'] + ': ' + item['meaning'] }.join("\n\n")
      puts "\n" + Inbound::MISSING_FOLDERS + missing.join(', ') if missing.any?
      puts "\nReview your answers here, then run \"send\".\n  " + Pages.write_send_page(state) if answers_to_send(found)
    end

    def do_more(state)
      steps = Person.more(state)
      puts "\n" + (steps.empty? ? 'Nothing checked for where you live yet. The letters are still yours to send.' : steps.join("\n\n"))
    end

    RUBYGEMS = 'https://rubygems.org/api/v1/versions/fuck_data_brokers/latest.json'
    GEM = 'fuck_data_brokers'

    # How this copy got here: [way, the line that gets the newest]. A copy run from the repository's own files says
    # 1.0.0 whatever its age, and cannot tell how old it is.
    def how_installed(package = nil)
      package = Pathname(package || __dir__).expand_path
      top = package.parent.parent
      if package.parent.basename.to_s == 'lib' && top.join('fuck_data_brokers.rb').file?
        return ['homebrew', 'brew upgrade fuck-data-brokers'] if package.each_filename.include?('Cellar') # Homebrew installs the launcher and lib from the gem's source

        return top.join('.git').exist? ? ['git', 'git -C "' + top.to_s + '" pull'] : ['download', 'gem install ' + GEM]
      end
      ['gem', 'gem update ' + GEM]
    end

    def version_line
      'fuck_data_brokers ' + VERSION + (%w[download git].include?(how_installed[0]) ? ' (an undated copy from the repository)' : '')
    end

    # True when the newest release, `latest`, comes after `installed`, the version running here. Both look like
    # 1.0.0 or 1.0.0.post202612081119: a list update is a post-release stamped with the minute it was built.
    def newer(installed, latest)
      rank = lambda do |version| # 1.0.0 < 1.0.0.post202612081119 < 1.0.1, the order releases are numbered in
        release, _, post = version.partition('.post')
        numbers = release.split('.', -1).map { |part| Integer(part.strip, 10) }
        numbers.pop while numbers.any? && numbers.last.zero? # 1.0 and 1.0.0 are the same release
        [numbers, post.empty? ? -1 : Integer(post.strip, 10)]
      end
      # A copy AHEAD of the registry's answer (it can lag a minute behind a release already installed) is not told to go back.
      ((rank.call(latest) <=> rank.call(installed)) || 0).positive?
    rescue ArgumentError, TypeError # a kind of number this project never publishes: any difference is worth mentioning
      latest != installed
    end

    # One HTTPS GET for the update and leak checks: [status, body], at most `limit` bytes of the body.
    def https_get(url, headers, limit)
      uri = URI(url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, verify_mode: OpenSSL::SSL::VERIFY_PEER, open_timeout: 15, read_timeout: 15) do |http|
        data = +''.b
        response = http.request(Net::HTTP::Get.new(uri, headers)) do |answer|
          answer.read_body { |chunk| data << chunk if data.bytesize < limit }
        end
        raise IOError, 'HTTP Error ' + response.code + ': ' + response.message.to_s unless response.code == '200'

        data[0, limit]
      end
    end

    class << self
      # What fetches a page for "update" and "password". The tests put a stand-in here.
      attr_accessor :fetcher
    end
    self.fetcher = method(:https_get)

    NETWORK_ERRORS = [SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError].freeze

    # Which version this is, whether RubyGems has a newer one, and the one line that gets it. It only looks: the person's
    # own installer fetches and checks the new copy, and the tool never changes its own files (issue #101).
    def do_update(_state = nil)
      way, line = how_installed
      data = Util.pick(ENV['FDB_HOME'], File.join(Dir.home, '.fuck_data_brokers'))
      if way == 'download'
        puts "This copy came from a download of the repository. Those copies do not record when they were made, so this one\n" \
             "cannot tell whether a newer one is out. Install it once as a gem, and \"update\" can tell you from then on:\n    " + line +
             "\nYour details, letters and replies stay where they are, in " + data + '.'
        return
      end
      if way == 'git'
        puts "This copy is a clone of the repository. The newest version is one pull away:\n    " + line
        return
      end
      begin
        body = fetcher.call(RUBYGEMS, { 'User-Agent' => 'fuck_data_brokers/' + VERSION + ' (checks for a newer version)', 'Accept' => 'application/json' }, 32 * 1024 * 1024)
        latest = JSON.parse(body).fetch('version').to_s
        raise ArgumentError, 'its answer was not a version number' unless latest.match?(/\A[0-9A-Za-z.+!-]{1,60}\z/)
      rescue *NETWORK_ERRORS, ArgumentError, KeyError, TypeError, NoMethodError, JSON::ParserError, EncodingError => e
        raise Errors::Oops, 'Could not ask RubyGems for the newest version (' + e.message + '). Nothing was changed.'
      end
      unless newer(VERSION, latest)
        puts 'This is version ' + VERSION + ', the newest on RubyGems.'
        return
      end
      puts 'This is version ' + VERSION + '. RubyGems has a newer one, ' + latest + ". Get it with:\n    " + line +
           (way == 'homebrew' ? "\nHomebrew's copy follows RubyGems once a day, so it can be up to a day behind." : '') +
           "\nYour details, letters and replies stay where they are, in " + data + '.'
    end

    PWNED_RANGE = 'https://api.pwnedpasswords.com/range/'

    # How many times Have I Been Pwned has seen this exact password in leaks. Only the first five characters of its
    # SHA-1 fingerprint leave this computer. The service answers with every fingerprint that starts with them, padded
    # with dummies so even the answer's size says nothing, and the match is made here.
    def times_leaked(password)
      fingerprint = Digest::SHA1.hexdigest(password.encode('UTF-8')).upcase # the service's lookup format, not a password store
      begin
        body = fetcher.call(PWNED_RANGE + fingerprint[0, 5], { 'User-Agent' => 'fuck_data_brokers/' + VERSION + ' (password leak check)', 'Add-Padding' => 'true' }, 4 * 1024 * 1024)
        text = body.dup.force_encoding(Encoding::US_ASCII)
        raise ArgumentError, "'ascii' codec can't decode the answer" unless text.valid_encoding?

        lines = Util.splitlines(text).map(&:strip).reject(&:empty?)
      rescue *NETWORK_ERRORS, ArgumentError => e
        raise Errors::Oops, 'Could not ask Have I Been Pwned (' + e.message + '). At most the first five characters of the fingerprint went out.'
      end
      if lines.empty? || !lines.all? { |line| line.match?(/\A[0-9A-F]{35}:[0-9]+\z/) } # a captive portal's page is not "never leaked"
        raise Errors::Oops, 'Have I Been Pwned answered with something that is not its list of fingerprints. Nothing was decided; try again later.'
      end

      found = lines.find { |line| line[0, 35] == fingerprint[5..] } # padding lines count 0
      found ? found[36..].to_i : 0
    end

    # What to tell the person once the count is in.
    def verdict(count)
      return 'Leaked. This exact password shows up ' + thousands(count) + ' times in known breaches. Change it everywhere you use it.' if count.positive?

      'Not in any known leak. That means nobody has leaked it yet, not that it is a good password.'
    end

    # Asks for a password without showing it, checks it, and forgets it. It is never kept or written anywhere, and
    # MCP has no tool for it: an AI that drives this tool would read the password.
    def do_password(_state = nil)
      puts "Check whether a password of yours is in a known leak. It is not shown, not kept, and never leaves this computer:\n" \
           'only the first five characters of its SHA-1 fingerprint go to Have I Been Pwned.'
      password = Prompts.read_prompt('Password (Enter to skip): ', secret: true)
      if password.empty?
        puts 'Nothing checked.'
        return
      end
      puts verdict(times_leaked(password))
    end

    def attempt(action = nil, gap = '', &block)
      (action || block).call
      0 # whatever a command returns, working is 0
    rescue Errors::Oops => e
      puts gap + e.message
      1
    rescue EOFError, Interrupt
      puts "\nStopped. Nothing was lost."
      130
    rescue *NETWORK_ERRORS, Outbound::SMTPError => e
      puts gap + Outbound.explain(e)
      1
    end

    def do_update_list(file, files)
      begin
        keys = Registry::SOURCES.map { |source| source['key'] }
        if files.any? { |item| !item.include?('=') } || files.any? { |item| !keys.include?(item.split('=', 2)[0]) }
          raise Errors::Oops, 'Use --from KEY=FILE with one of: ' + keys.join(', ')
        end

        report = Registry.write_list(file, files.to_h { |item| item.split('=', 2) })
      rescue Errors::Oops, ArgumentError => e
        puts e.message
        return 1
      end
      print [['new:  ', 'new'], ['gone: ', 'gone'], ['problem: ', 'problems']].flat_map { |label, key| report[key].map { |name| label + name + "\n" } }.join
      puts report['line']
      0
    end

    def do_find(state, text)
      found = Roster.find_brokers(state, text)
      shown = Tracker.request_states(state)
      # Issue 115: each letter's reference under its company, for a reply whose subject line lost it.
      listing = found['brokers'].map do |broker|
        '  ' + broker['name'] + '  <' + Util.pick(broker['email'], 'no email, form only') + '>  ' + broker['status'] + "\n" +
          broker['requests'].map do |r|
            parts = [r['ref'], Util.present?(r['sent']) ? 'sent ' + r['sent'] : '', shown[r['ref']], Util.present?(r['theirs']) ? 'their number ' + r['theirs'] : '']
            '      ' + parts.select { |part| Util.present?(part) }.join('  ') + "\n"
          end.join
      end.join
      puts listing + found['matching'].to_s + ' brokers match.' + (found['matching'] > 50 ? ' Showing the first 50.' : '')
    end

    # Every request on one line, with the broker's own number for it (issue 115).
    def do_list(state, text = '', page = 1, hide = false, theirs = nil)
      if theirs
        request = Tracker.set_their_ref(state, theirs[0], theirs[1])
        puts 'Noted: ' + request['ref'] + ' is ' + request['their_ref'] + ' to them.'
        return
      end
      shown = Tracker.listing(state, text, page, hide)
      if shown['rows'].empty?
        puts 'No requests' + (Util.present?(text) ? ' to a company whose name contains "' + text + '"' : ' yet. Run "letters" to write the first ones') + '.'
        return
      end
      head = { 'ref' => 'reference', 'sent' => 'sent', 'state' => 'where it stands', 'theirs' => 'their number', 'company' => 'company' }
      rows = [head] + shown['rows'].map { |row| row.merge('sent' => Util.pick(row['sent'], 'not sent')) }
      width = %w[ref sent state theirs].to_h { |key| [key, rows.map { |row| row[key].length }.max] }
      table = rows.map { |row| '  ' + width.map { |key, size| row[key].ljust(size) }.join('  ') + '  ' + row['company'] + "\n" }.join
      puts table + shown['requests'].to_s + (shown['requests'] == 1 ? ' request.' : ' requests.') +
           (shown['pages'] > 1 ? ' Page ' + shown['page'].to_s + ' of ' + shown['pages'].to_s + '.' : '') +
           (shown['page'] < shown['pages'] ? ' Next: list --page ' + (shown['page'] + 1).to_s + '.' : '') +
           (hide ? '' : ' Their number shows once a reply gives one; "list --theirs REF NUMBER" notes one by hand.')
    end

    def do_skip(state, text, undo)
      done = Roster.skip_brokers(state, text, undo)
      if done.key?('set_aside')
        puts 'Set aside, not sent: ' + (done['set_aside'].empty? ? 'nothing was waiting to go for that request' : done['set_aside'].join(', ')) + '.'
        return
      end
      names = done['brokers']
      puts (undo ? 'No longer skipping ' : 'Skipping ') + names.size.to_s + ' brokers' + (names.any? ? ': ' + names.first(8).join(', ') + (names.size > 8 ? ' ...' : '') : '.')
    end

    # Turn letters to work-contact sellers on or off. From the menu (no switch given) it explains and asks.
    def do_business(state, switch = nil)
      if switch.nil?
        now = Roster.business(state)
        puts "\n" + now['what'] + "\n\nRight now they are " + (now['written_to'] ? 'written to.' : 'not written to.')
        switch = { 'y' => 'on', 'n' => 'off' }.fetch(Prompts.ask('Write to them? (y/n, Enter to leave it as it is)').downcase[0, 1], '')
      end
      done = Roster.business(state, { 'on' => true, 'off' => false }[switch])
      puts done['companies'].to_s + ' companies on your list sell work contacts. They are ' +
           (done['written_to'] ? 'written to: the next "letters" or "auto" includes them.' : 'not written to.') +
           (Util.present?(switch) ? '' : ' Run "business on" or "business off" to change it.')
    end

    # View social media, shops and big tech (app-*) pages, or turn avoiding all app-* emails and forms on or off.
    def do_apps(state, text = '', off = false, on = false)
      raise Errors::Oops, 'Choose either --off or --on, not both.' if off && on

      raw = text.to_s.strip
      raise Errors::Oops, 'Use "apps --off" or "apps --on" by itself to change the setting, or "apps TEXT" to search platforms.' if (off || on) && !raw.empty?

      off, on, raw = raw.downcase == 'off', raw.downcase == 'on', '' if !off && !on && %w[off on].include?(raw.downcase)
      if off || on
        done = Roster.app_policy(state, off ? true : false)
        if done['avoid_apps']
          counts = done['platforms'].to_i.positive? ? ' (' + done['platforms'].to_s + ' platforms, ' + done['with_email'].to_s + ' with email)' : ''
          puts "\nApp platforms (app-*): OFF — avoiding all app-* entries" + counts + '.'
          puts 'No new letters or forms will be written to any app-* platform, even with --match. Requests already sent carry on.'
          if done['removed_drafts'].to_i.positive?
            puts 'Removed ' + done['removed_drafts'].to_s + ' unsent app-* draft' + (done['removed_drafts'] == 1 ? '' : 's') + '.'
          end
          puts 'Run "apps on" (or "apps --on") to allow named app-* platforms again.'
        else
          puts "\nApp platforms (app-*): ON only when named with --match."
          puts 'Plain "letters", "forms" and "auto" still skip them. Run "apps off" (or "apps --off") to avoid all app-* platforms completely.'
        end
        return
      end
      if Roster.apps_avoided(state)
        puts "\nApp platforms (app-*): OFF — avoiding new app-* letters and forms. Run \"apps on\" to allow named ones."
      else
        puts "\nApp platforms (app-*): ON only when named with --match. Run \"apps off\" to avoid all app-* entries."
      end
      Prompts.show(Roster.apps(state, raw))
    end

    # Show the platforms' own pages first, then offer the switch below them.
    def apps_menu(state)
      Prompts.show(Roster.apps(state))
      now = Roster.app_policy(state)
      counts = now['platforms'].to_i.positive? ? ' (' + now['platforms'].to_s + ' platforms, ' + now['with_email'].to_s + ' with email)' : ''
      puts "\n" + now['what']
      if now['avoid_apps']
        puts "\nRight now: avoiding all app-* platforms" + counts + ' (no new app-* letters or forms; requests already sent carry on).'
      else
        puts "\nRight now: app-* platforms" + counts + ' are written to only when named with --match.'
      end
      choice = { 'y' => 'on', 'n' => 'off' }.fetch(Prompts.ask('Allow writing to app-* platforms when named with --match? (y/n, Enter to leave it as it is)').strip.downcase[0, 1], '')
      do_apps(state, '', choice == 'off', choice == 'on') unless choice.empty?
    end

    def do_noid(state, ref)
      result = Tracker.form_demands_id(state, ref)
      puts "\n" + result['broker'] + ': ' + result['meaning']
      puts "\nYour answer is written and on your send page:\n  " + Pages.write_send_page(state) + "\n\n" + result['answer']['body'] if result['answer']
    end

    def do_form_problem(state, ref = nil, reason = nil)
      ref = Prompts.ask('Request reference (req-...)') if ref.nil?
      reason = Prompts.ask('Type broken for a failed form or verification link, details to decline extra information, or retry to resume').downcase if reason.nil?
      result = Tracker.form_problem(state, ref, reason)
      if result['answer']
        puts "\nA follow-up is ready for review. Nothing has been sent. Use \"send\" to send queued mail."
        puts Pages.write_send_page(state)
      elsif reason == 'retry'
        puts "\nThe request is open again."
        puts Pages.write_forms_page(state) if Records.form_waiting(state['requests'][result['ref']])
      else
        puts "\nThis request is on hold. There is no working email thread to follow up on. " \
             'Check the broker’s privacy page for another route. Use "formproblem" with the saved reference and "retry" to resume.'
      end
    end

    def do_checkform(state, ref, url = '')
      found = FormCheck.form_check(state, ref, url)
      puts "\n" + found['broker'] + ': ' + found['url'] + "\n" + found['meaning']
      found['fields'].each do |field|
        next unless field['required'] != 'no' || !['', *FormCheck::LETTER_GIVES].include?(field['asks'])

        puts '  ' + { 'yes' => 'required ', 'sometimes' => 'sometimes', 'no' => 'optional ' }[field['required']] + '  ' + field['label'] +
             (Util.present?(field['asks']) ? '  (' + field['asks'] + ')' : '')
      end
    end

    def do_auto(state, limit, send, read)
      done = Tracker.routine(state, limit, send: send, read: read)
      [['Brokers new to the list: ', done['new_brokers'], nil], ['Letters written:         ', done['letters_written'], nil], ['Reminders written:       ', done['reminders_written'], nil],
       ['Sent:                    ', done['sent'].count { |s| !s.include?('(bounced') }, nil], ['Waiting for you to send: ', done['waiting_to_send'], 'send_page'],
       ['Forms waiting for you:   ', done['forms_waiting'], 'forms_page']].each do |label, value, page|
        puts label + value.to_s + (page && value.positive? ? '   ' + done[page] : '')
      end
      puts 'Brokers to complain about: ' + done['complaints_ready'].to_s + '   run "chase" to see where' if done['complaints_ready'].positive?
      puts done['notes'].join("\n") if done['notes'].any?
    end
  end
end
