# frozen_string_literal: true

require_relative 'addresses'
require_relative 'clock'
require_relative 'errors'
require_relative 'laws'
require_relative 'outbound'
require_relative 'person'
require_relative 'records'
require_relative 'templates'

module FuckDataBrokers
  # Each request from draft to done: writing, sending, chasing, the whole routine, and where things stand.
  module Tracker
    SILENCE_DAYS = 14
    AGAIN_DAYS = 180

    module_function

    # Write first letters for brokers that have an email address and no request yet. `match` keeps it to
    # brokers whose name contains that text. With `forms`, it is the brokers with no email address instead.
    def prepare(state, limit = 20, match = '', forms: false, everything: false)
      profile, law = Person.need_profile(state), Person.law_of(state)
      # A broker that said "done" or "nothing here" is asked again after AGAIN_DAYS: they buy the same data again. No law sets the number.
      asked = state['requests'].values.select { |r| forms || !%w[done no_record].include?(r['state']) || r['sent_at'] > Clock.now - AGAIN_DAYS * Clock::DAY }.map { |r| r['broker'] }.uniq
      asked |= asked.filter_map { |key| state['brokers'][key]['same_as'] if state['brokers'].key?(key) } # a letter to one copy of a company asks the company
      skipped, want, made = state['skip'] || [], match.to_s.strip.downcase, []
      Util.stable_sort(state['brokers']) { |(_, b)| b['name'].downcase }.each do |key, broker|
        break if made.size >= limit
        next if asked.include?(key) || skipped.include?(key) || Util.present?(broker['same_as']) || !broker['name'].downcase.include?(want) ||
                !app_ok(state, key, want) || !broker.fetch('only', Laws::PLACES.keys).include?(profile['place']) || !business_ok(state, broker, want) ||
                (forms ? Util.present?(broker['email']) || Util.blank?(Addresses.form_url(broker)) : Util.blank?(broker['email']))

        ref = Records.new_ref
        mine = Person.for_broker(profile, broker)
        subject, body = write_letter(mine, broker, key, law, ref, forms, everything)
        request = { 'ref' => ref, 'broker' => key, 'law' => law, 'state' => 'draft', 'subject' => subject, 'body' => body, 'sent_at' => 0, 'due_at' => 0, 'answers' => [] }
        if forms
          request['via'] = 'form'
        else
          request['draft'] = Outbound.write_draft(mine, broker['email'], subject, body, ref, 'request')
        end
        Records.log(request, forms ? 'Form sheet written.' : 'Letter written.')
        state['requests'][ref] = request
        made << request
      end
      made
    end

    # A platform (app-*) is never written to unless named with --match, and never at all when app emails are off.
    def app_ok(state, key, want)
      return true unless Roster.app?(key)

      !Roster.apps_avoided(state) && !want.empty?
    end

    # Issue #94: a company that sells the contact details of people at work (B2B lists for sales teams) is a class of
    # its own. It gets a letter only when the person asked for that class. Any other broker is always fine here.
    # state['business'] is true once they ran "business on"; `want` is the text given to letters --match, lower case, '' if none.
    # Naming one in full writes to that one only: a word that merely appears in its name ("data") never opens the class.
    def business_ok(state, broker, want)
      Util.blank?(broker['business']) || Util.present?(state['business']) || want == broker['name'].downcase
    end

    # A first letter, or the text for the broker's own form. A platform letter asks for everything only when told to.
    def write_letter(profile, broker, key, law, ref, forms, everything = false)
      return [Laws::LAW_NAME[law] + ' [' + ref + ']', Templates.form_text(profile, law, ref, key)] if forms

      Templates.first_letter(profile, broker, law, ref, key.start_with?('app-') ? everything : nil)
    end

    # True for a request whose letter or form text no broker has seen yet, so it can still be written again:
    # a first letter or form sheet not sent, or the form waiting after a first letter bounced.
    def not_gone_out(request)
      Util.blank?(request['sent_at']) && %w[draft form form_blocked].include?(request['state'])
    end

    # Your details changed (issue #52): every letter and form text that has not gone out is written again from them,
    # so no broker is sent an old name, address or law. One for a broker that holds no one from where you live now is dropped.
    def redraft(state)
      profile, law, done = Person.need_profile(state), Person.law_of(state), []
      (state['requests'] || {}).to_a.each do |ref, request|
        broker = (state['brokers'] || {})[request['broker']]
        forms = Records.form_waiting(request) || request['state'] == 'form_blocked'
        next if !broker || !not_gone_out(request)

        if Roster.apps_avoided(state) && Roster.app?(request['broker'])
          state['requests'].delete(ref)
          next
        end
        unless broker.fetch('only', Laws::PLACES.keys).include?(profile['place'])
          state['requests'].delete(ref) if Util.blank?(request['sent_at']) # never reached them: thrown away, as forget() does. One that went out keeps its record.
          next
        end
        mine = Person.for_broker(profile, broker)
        subject, body = write_letter(mine, broker, request['broker'], law, ref, forms, request['body'].include?(Templates::APP_ALL))
        body = Templates.with_id_wall(body, ref) if !forms && request['body'].include?(Templates::ID_WALL) # it goes by email because their form demanded ID, and still says so
        next if [subject, body, law] == [request['subject'], request['body'], request['law']]

        request.merge!('law' => law, 'subject' => subject, 'body' => body)
        request['draft'] = Outbound.write_draft(mine, broker['email'], subject, body, ref, 'request') unless forms
        Records.log(request, 'Written again with your new details.')
        done << ref
      end
      done
    end

    # For brokers with no email address: the form you fill in yourself, with everything ready to paste.
    # You are the person, so you press submit and you do any CAPTCHA. Nothing is bypassed and nothing is submitted for you.
    def prepare_forms(state, limit = 10, match = '')
      prepare(state, limit, match, forms: true)
    end

    # A reminder interval, not an exact legal deadline. Pause over the New Zealand summer break.
    def first_wait(law, sent)
      days = Laws::DEADLINE_DAYS[law]
      return days unless law == 'nz_privacy'

      elapsed = 0
      while days.positive?
        elapsed += 1
        month_day = Clock.day(sent + elapsed * Clock::DAY)[5..]
        days -= 1 if month_day > '01-15' && month_day < '12-25'
      end
      elapsed
    end

    # Record what the person sent themselves. A reference stands for what waits to go for that request: its first
    # letter or form, or its follow-up; REF:LABEL names one of several follow-ups waiting under it.
    def mark_sent(state, refs)
      wanted = refs.map { |ref| ref.to_s.strip.partition(':').values_at(0, 2) }.uniq
      first = ->(ref, label) { label.empty? && %w[draft form].include?((state['requests'][ref] || {})['state']) }
      # Every reference is checked before any is recorded: one that does not say which of its emails went records nothing.
      picks = wanted.map { |ref, label| [ref, first.call(ref, label) ? nil : Records.follow_up(state, ref, label, 'sent')] }
      done = []
      picks.each do |ref, pick|
        request = state['requests'][ref]
        if !pick && request && %w[draft form].include?(request['state'])
          reminder = Util.present?(request['reminded'])
          words = Records.form_waiting(request) ? (reminder ? 'Reminder form' : 'Form') + ' submitted' : 'Sent'
          request.delete('email_body')
          days = reminder ? SILENCE_DAYS : first_wait(request['law'], Clock.now)
          request.merge!('state' => 'sent', 'sent_at' => Util.pick(request['sent_at'], Clock.now), 'due_at' => Clock.now + days * Clock::DAY)
          request['reminded'] = Clock.now if reminder
          Records.log(request, words + '. They have until ' + Clock.day(request['due_at']) + '.')
          done << ref
        end
        done.concat(Records.clear_mail(state, pick || ->(item) { item['ref'] == ref }))
      end
      done
    end

    HELD = 'An assistant added these companies, so nobody has checked their addresses, and the tool does not send to them on its own. ' \
           'Their letters are on your send page: look at each address and send it yourself, or run "add" with the same name and address to say you have seen it.'

    # Mail waiting for a company an assistant added and the person has not seen: {reference => company}.
    def held(state)
      Records.unsent(state).select { |item| state['brokers'][state['requests'][item['ref']]['broker']]['unseen'] }.to_h { |item| [item['ref'], item['broker']] }
    end

    # Only mail the tool can send now. Follow-ups do not count against the first-letter limit.
    def send_queue(state, limit)
      blocked = held(state)
      items = Records.unsent(state).reject { |item| blocked.key?(item['ref']) }
      items.reject { |i| i['label'] == 'request' } + items.select { |i| i['label'] == 'request' }.first([0, limit].max)
    end

    # Send what is waiting: follow-ups first, then first letters, up to the limit. Each one is recorded the moment
    # the mail server accepts it and the record is saved, so stopping half way never sends anything twice.
    # An address the server refuses is a bounce, as if they had written back, and never holds up the rest.
    def send_all(state, limit = 20, password = nil, interactive: false)
      profile = Person.need_profile(state)
      items, done = send_queue(state, limit), []
      items = items.map { |i| i.merge('sender' => Person.for_broker(profile, state['brokers'][state['requests'][i['ref']]['broker']])['email']) }

      accepted = lambda do |item, bounced: false|
        request = state['requests'][item['ref']]
        raise Errors::Oops, 'The mail server rejected the SimpleLogin reverse alias. The broker address and queued letter are unchanged.' if bounced && item['relay']

        if bounced # as a bounce reply: their form if they have one, otherwise the address is dead
          Records.clear_mail(state, ->(m) { m['ref'] == item['ref'] }, sent: false)
          request['bounced_to'] = item['to']
          if Util.present?(Addresses.form_url(state['brokers'][request['broker']]))
            request.merge!('state' => 'form', 'via' => 'form', 'body' => Templates.form_text(profile, request['law'], item['ref']))
          else
            request['state'] = 'bounced'
          end
          Records.log(request, 'Bounced: ' + item['to'] + ' does not exist.')
          done << item['ref'] + ' (bounced: ' + item['to'] + ' does not exist)'
          Storage.save(state)
          next
        end
        request['sent_ids'] = (request['sent_ids'] || []).last(9) + [item['message_id']] if Util.present?(item['message_id']) # the last few IDs its letters went out with: a bounce that carries one is believed
        if item['label'] == 'request'
          mark_sent(state, [item['ref']])
          done << item['ref']
        else
          done.concat(Records.clear_mail(state, ->(m) { m['ref'] == item['ref'] && m['label'] == item['label'] }))
        end
        Storage.save(state)
      end

      settings = MailSettings.load(profile)
      begin
        return done if items.empty?

        if Util.present?(state['simplelogin']) # one at a time, as each goes out: an alias is saved before the next is asked for
          plain = items
          items = Enumerator.new { |out| plain.each { |item| out << SimpleLogin.route(state, item) } }
        end
        if CloudMail::PROVIDERS.key?(settings['transport'])
          Outbound.api_send(CloudMail.connect(settings, interactive: interactive), profile, items, accepted)
        else
          Outbound.smtp_send(profile, items, password, accepted)
        end
      rescue Errors::Oops => e
        raise Errors::Oops, done.size.to_s + ' recorded before stopping. ' + e.message if done.any?

        raise
      rescue SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Outbound::SMTPError => e
        if done.any?
          raise Errors::Oops, done.size.to_s + ' sent and recorded, then it stopped: ' + Outbound.explain(e) + ' Run "send" again for the rest; nothing will be sent twice.'
        end
        raise Errors::Oops, Outbound.explain(e) if Outbound.limited(e) # said plainly to the person and to an AI over MCP, not as a raw server code

        raise
      end
      done
    end

    # Report a problem by choice. Reading a form or a verification email never triggers this.
    def form_problem(state, ref, reason)
      profile = Person.need_profile(state)
      ref = ref.to_s.strip
      request = state['requests'][ref]
      raise Errors::Oops, 'No request with reference ' + ref + '.' unless request

      broker = state['brokers'][request['broker']]
      # Use the saved reference for instructions, never a value pasted at the prompt.
      ref = request['ref']
      result = { 'ref' => ref, 'broker' => broker['name'], 'kind' => 'form_' + reason.to_s, 'answer' => nil }
      raise Errors::Oops, 'You skipped this broker. Nothing was changed.' if (state['skip'] || []).include?(request['broker'])
      raise Errors::Oops, 'App platforms are currently excluded.' if Util.blank?(request['sent_at']) && Roster.apps_avoided(state) && Roster.app?(request['broker'])

      if reason == 'retry'
        raise Errors::Oops, 'Only a request on hold can be resumed.' unless request['state'] == 'form_blocked'

        request['state'] = request.delete('form_previous')
        Records.log(request, 'Form problem set aside. Resumed the request.')
        result['meaning'] = Records.form_waiting(request) ? 'The request is back on your forms page.' : 'The request is open again.'
        return result
      end
      raise Errors::Oops, 'Choose broken, details or retry.' unless %w[broken details].include?(reason)
      unless Records.form_waiting(request) || (Util.present?(request['sent_at']) && %w[sent acknowledged answered].include?(request['state']))
        raise Errors::Oops, 'Choose a pending form or an open request you already sent. See "list".'
      end
      raise Errors::Oops, 'You already reported this problem to the broker.' if request['answers'].include?(result['kind'])
      raise Errors::Oops, 'This request already has mail waiting. Review it before writing another answer.' if (state['mail'] || []).any? { |m| m['ref'] == ref && m['label'] != 'reminder' }

      # A registry can still list an address that bounced. Older records only have the log.
      to = broker['email']
      bounced = request.key?('bounced_to') ? request['bounced_to'] == to : (request['log'] || []).any? { |line| line.include?('  Reply: bounced.') || line.include?('  Bounced: ') }
      previous = request['state']
      if Util.blank?(request['sent_at']) || Util.blank?(to) || bounced
        request.merge!('state' => 'form_blocked', 'form_previous' => previous)
        result['meaning'] = 'This request is on hold. There is no working email thread to follow up on. ' \
                            'Check the broker’s privacy page for another route. Run "formproblem ' + ref + ' retry" to resume.'
      else
        kind = result['kind']
        subject, body = Templates.answer_letter(profile, broker, request['law'], request, kind)
        draft = Records.queue(state, profile, broker, ref, 'answer-' + kind, subject, body)
        request['answers'] << kind
        request.merge!('state' => 'form_followup', 'form_previous' => previous)
        result['answer'] = { 'to' => to, 'subject' => subject, 'body' => body, 'draft' => draft, 'kind' => kind }
        result['meaning'] = 'A follow-up is ready for review. Nothing has been sent. Use "send" to send queued mail.'
      end
      Records.clear_mail(state, ->(item) { item['ref'] == ref && item['label'] == 'reminder' }, sent: false)
      Records.log(request, reason == 'broken' ? 'Form or verification link broken.' : 'Declined extra personal details.')
      result
    end

    WALL_WHY = 'takes requests only through a form that demands an identity document'

    # Their form wants a photo of your ID. Closing the tab is right, and it is not the end: the request goes on
    # in writing, and if they still refuse it goes to the regulator. Refusing to hand over ID is not giving up.
    def form_demands_id(state, ref)
      profile = Person.need_profile(state)
      request = state['requests'][ref.to_s.strip]
      raise Errors::Oops, 'No request with reference ' + ref.to_s + '.' unless request
      unless Records.form_waiting(request) || (request['via'] == 'form' && %w[sent acknowledged answered].include?(request['state']))
        raise Errors::Oops, 'That request is not waiting on a form.'
      end
      if Roster.apps_avoided(state) && Roster.app?(request['broker']) && Util.blank?(request['sent_at'])
        raise Errors::Oops, 'App platforms (app-*) are currently excluded. Run "apps on" first if you want to email this platform.'
      end

      broker = state['brokers'][request['broker']]
      profile = Person.for_broker(profile, broker)
      Records.log(request, 'Their form demands an identity document.')
      if Util.present?(request['sent_at']) && Util.present?(broker['email'])
        # They already have the request by email and sent you to the form: answer the demand as any ID demand.
        return Replies.read_reply(state, request['ref'], 'Your form requires a government-issued photo ID.')
      end

      result = { 'ref' => request['ref'], 'broker' => broker['name'], 'kind' => 'wants_id', 'answer' => nil }
      if Util.present?(broker['email'])
        subject, body = Templates.first_letter(profile, broker, request['law'], request['ref'])
        body = Templates.with_id_wall(body, request['ref'])
        request.delete('via')
        request.merge!('state' => 'draft', 'subject' => subject, 'body' => body, 'draft' => Outbound.write_draft(profile, broker['email'], subject, body, request['ref'], 'request'))
        result['meaning'] = 'You did the right thing. Your request now goes to them by email instead, and says why. It is on your send page.'
        return result
      end
      request['state'] = 'id_wall'
      regulator, how = Laws::REGULATOR[request['law']]
      result['meaning'] = 'This broker publishes no email address and its only form demands your ID. ' +
                          (regulator.empty? ? how : 'That is a refusal. Complain to ' + regulator + '. ' + how)
      result
    end

    def waiting_for_reply(request)
      # A successful opt-out settles a removal form. A letter also asked for deletion.
      %w[sent acknowledged answered].include?(request['state']) || (request['state'] == 'suppressed' && request['via'] != 'form')
    end

    # Reminders for brokers that went quiet, and where to complain about the ones that refused twice or never answered.
    def chase(state)
      profile, out, skipped = Person.need_profile(state), { 'reminders' => [], 'complaints' => [] }, state['skip'] || []
      queued = (state['mail'] || []).map { |item| item['ref'] }
      state['requests'].values.reject { |r| skipped.include?(r['broker']) }.each do |request| # a broker you skip is never written to
        broker, waiting = state['brokers'][request['broker']], waiting_for_reply(request)
        if waiting && Util.present?(request['due_at']) && request['due_at'] < Clock.now && Util.blank?(request['reminded'])
          subject, body = Templates.reminder_letter(profile, broker, request['law'], request)
          if Util.present?(broker['email'])
            request['reminded'] = Clock.now
            Records.log(request, 'Reminder written.')
            out['reminders'] << { 'ref' => request['ref'], 'broker' => broker['name'], 'to' => broker['email'], 'subject' => subject, 'body' => body,
                                  'draft' => Records.queue(state, profile, broker, request['ref'], 'reminder', subject, body) }
          elsif Util.present?(FormCheck.request_form(state, request))
            request.merge!('state' => 'form', 'via' => 'form', 'body' => body, 'reminded' => Clock.now)
            Records.log(request, 'Reminder placed on your forms page.')
            out['reminders'] << { 'ref' => request['ref'], 'broker' => broker['name'], 'form' => FormCheck.request_form(state, request), 'body' => body }
          end
          next
        end
        next if queued.include?(request['ref']) # a reminder or notice still waiting to go has not been ignored: nobody has it yet (issue 113)

        regulator, how = Laws::REGULATOR[request['law']]
        why = if request['answers'].include?('final_notice') && (request['notice_due'] || 0) < Clock.now && !%w[done no_record suppressed].include?(request['state'])
                'refused twice and ignored the final notice'
              elsif waiting && Util.present?(request['reminded']) && request['reminded'] + SILENCE_DAYS * Clock::DAY < Clock.now
                (request['state'] == 'sent' ? 'never answered' : 'did not carry it out') + ', even after a reminder'
              elsif request['state'] == 'id_wall'
                WALL_WHY
              else
                ''
              end
        next if why.empty? || regulator.empty?

        out['complaints'] << { 'ref' => request['ref'], 'broker' => broker['name'], 'why' => why, 'regulator' => regulator, 'how' => how,
                               'include' => why == WALL_WHY ? 'A screenshot of the form demanding the document, and the address of that page.' :
                                 'Your original request (' + Clock.day(request['sent_at']) + '), anything the broker wrote back, and your reminder or final notice.' }
      end
      out
    end

    # Everything that needs no decision from you, in one go: refresh the broker list, write the next letters,
    # write reminders for brokers that are late, rebuild your pages, and send if you asked for that. Safe to run
    # as often as you like and built to be put on a schedule; it never writes to the same broker twice.
    def routine(state, limit = 20, send: false, read: false)
      Person.need_profile(state)
      done = { 'new_brokers' => 0, 'letters_written' => 0, 'forms_waiting' => 0, 'reminders_written' => 0, 'complaints_ready' => 0, 'sent' => [], 'notes' => [] }
      begin
        done['new_brokers'] = Roster.load_brokers(state)['new']
      rescue StandardError => e # the list you already have is still good
        done['notes'] << 'The broker list was not refreshed: ' + (e.message.empty? ? e.class.name : e.message)[0, 120]
      end
      done['letters_written'] = prepare(state, limit).size
      prepare_forms(state, limit)
      if read
        begin
          missing = []
          done['notes'] << Inbound.inbox(state, missing: missing).size.to_s + ' new replies read from your mailbox.'
          done['notes'] << Inbound::MISSING_FOLDERS + missing.join(', ') if missing.any?
        rescue StandardError => e # whatever went wrong there, the rest of the run still happens
          done['notes'] << 'Your mailbox was not read: ' + (e.message.empty? ? e.class.name : e.message)[0, 200]
        end
      end
      chased = chase(state)
      done['forms_waiting'] = state['requests'].values.count { |r| Records.form_waiting(r) }
      done['reminders_written'], done['complaints_ready'] = chased['reminders'].size, chased['complaints'].size
      done['waiting_to_send'] = Records.unsent(state).size
      done['send_page'] = Pages.write_send_page(state)
      done['forms_page'] = Pages.write_forms_page(state)
      if send
        settings = MailSettings.load(state['profile'])
        if !CloudMail::PROVIDERS.key?(settings['transport']) && Util.blank?(ENV['FDB_SMTP_PASS']) && !settings['remember']
          done['notes'] << 'Nothing was sent: set FDB_SMTP_PASS to your app password to send on a schedule, or open the send page.'
        else
          done['sent'] = send_all(state, [limit, 20].max) # letters already waiting go out whatever today's limit for new ones
          done['waiting_to_send'] = Records.unsent(state).size
        end
      end
      done
    end

    STATE_WORDS = { 'id_wall' => 'their only form demands ID', 'form' => 'they want their form filled in', 'draft' => 'letter written, not sent', 'sent' => 'sent, waiting',
                    'acknowledged' => 'they said "received"', 'answered' => 'you answered their excuse', 'answer_waiting' => 'answer written, not sent', 'refused' => 'refused twice',
                    'bounced' => 'their address is dead', 'done' => 'they say deleted', 'no_record' => 'they hold nothing', 'suppressed' => 'opted out, deletion unconfirmed',
                    'form_blocked' => 'on hold, no email follow-up', 'form_followup' => 'form follow-up written, not sent' }.freeze

    # A draft can be a form sheet. Use the same words on the list, in search and in the totals.
    def request_states(state)
      waiting = (state['mail'] || []).select { |item| item['label'].start_with?('answer-') }.map { |item| item['ref'] }
      state['requests'].values.to_h do |request|
        key, ref = request['state'], request['ref']
        words = if key == 'draft' && Records.form_waiting(request) then 'form sheet written, not submitted'
                elsif key == 'answered' && waiting.include?(ref) then STATE_WORDS['answer_waiting']
                else STATE_WORDS.fetch(key, key)
                end
        [ref, words]
      end
    end

    def status(state)
      counts = Hash.new(0)
      request_states(state).each_value { |words| counts[words] += 1 }
      brokers = state['brokers']
      { 'you' => (state['profile'] || {}).fetch('name', ''), 'brokers_known' => brokers.size, 'brokers_with_email' => brokers.values.count { |b| Util.present?(b['email']) },
        'requests' => state['requests'].size, 'by_state' => counts.sort.to_h,
        'overdue' => state['requests'].values.count { |r| waiting_for_reply(r) && Util.present?(r['due_at']) && r['due_at'] < Clock.now },
        'work_contact_sellers' => Util.present?(state['business']) ? 'written to' : 'not written to (run "business on" to change it)',
        'app_platforms' => Roster.apps_avoided(state) ? 'excluded; no app-* emails or forms (run "apps on" to change it)' : 'only when named with --match (run "apps off" to exclude all app-*)',
        'note' => 'A sent letter is not a deletion. "Done" means the broker said so.' }
    end

    # Every request on one line (issue 115): our reference, when it went, where it stands, the broker's own number for
    # it once a reply gave one, and the company. By company, then by when the letter went. `hide` leaves the companies and
    # their numbers out, for a list to share: the companies a person wrote to say a lot about that person.
    def listing(state, text = '', page = 1, hide = false, size = 50)
      want = text.to_s.strip.downcase
      company = ->(r) { (state['brokers'][r['broker']] || {}).fetch('name', r['broker']) }
      every = Util.stable_sort(state['requests'].values) { |r| [company.call(r).downcase, r['sent_at'] || 0, r['ref']] }
      numbered = every.map { |r| r['broker'] }.uniq.each_with_index.to_h { |key, n| [key, n + 1] }
      chosen = every.select { |r| company.call(r).downcase.include?(want) }
      pages = [1, -(-chosen.size / size)].max
      page = [[1, (page || 1).to_i].max, pages].min
      shown = request_states(state)
      rows = chosen[((page - 1) * size)...(page * size)].to_a.map do |r|
        { 'ref' => r['ref'], 'sent' => Util.present?(r['sent_at']) ? Clock.day(r['sent_at']) : '', 'state' => shown[r['ref']],
          'theirs' => hide ? (Util.present?(r['their_ref']) ? 'on record' : '') : r.fetch('their_ref', ''),
          'company' => hide ? 'company ' + numbered[r['broker']].to_s : company.call(r) }
      end
      { 'requests' => chosen.size, 'page' => page, 'pages' => pages, 'rows' => rows }
    end

    # The broker's own number for a request, given by hand: from a reply read somewhere else, or one the reader missed.
    def set_their_ref(state, ref, number)
      request = state['requests'][ref.to_s.strip]
      raise Errors::Oops, 'No request with reference ' + ref.to_s + '. "list" shows them all.' unless request

      number = Util.squash(number.to_s)
      raise Errors::Oops, 'Give their number as they wrote it, up to 60 characters.' if number.empty? || number.length > 60

      request['their_ref'] = number
      Records.log(request, 'Their reference, given by hand: ' + number + '.')
      request
    end

    def record_sent(state, refs)
      if refs == ['all']
        avoid = Roster.apps_avoided(state)
        drafts = state['requests'].values.select do |r|
          r['state'] == 'draft' && r['via'] != 'form' && Util.present?(state['brokers'][r['broker']]['email']) && !(avoid && Util.blank?(r['sent_at']) && Roster.app?(r['broker']))
        end.map { |r| r['ref'] }
        return mark_sent(state, drafts) + Records.clear_mail(state, ->(_item) { true })
      end
      mark_sent(state, refs)
    end
  end
end
