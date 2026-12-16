# frozen_string_literal: true

require 'json'
require 'securerandom'
require_relative 'addresses'
require_relative 'clock'
require_relative 'errors'
require_relative 'laws'
require_relative 'outbound'
require_relative 'person'
require_relative 'records'
require_relative 'registry'
require_relative 'templates'

module FuckDataBrokers
  # Your copy of the broker list: who is on it, who you skip, and what changed since your copy was made.
  module Roster
    module_function

    # With text: read one California registry file (used by the tests). Without: fetch every source.
    def import_registry(state, text = nil)
      return load_brokers(state) if text.nil?

      found = Registry.read_registry(text)
      raise Errors::Oops, 'The registry returned almost nothing, so nothing was imported.' if found.size < 20

      take(state, found)
    end

    def take(state, found)
      added = found.keys.count { |key| !state['brokers'].key?(key) }
      old_addresses = state['brokers'].transform_values { |broker| broker['email'] }
      old_subjects = state['brokers'].transform_values { |broker| broker['request_subject'] }
      found.each do |key, broker|
        state['brokers'][key] = (state['brokers'][key] || {}).merge(broker)
        state['brokers'][key].delete('request_subject') unless broker.key?('request_subject')
        if Util.blank?(broker['email'])
          Records.clear_mail(state, ->(item) { state['requests'].key?(item['ref']) && state['requests'][item['ref']]['broker'] == key }, sent: false)
        end
      end
      state['lists'] = Registry.shipped # the lists this copy was brought up to date with: see keep_current
      # A company the list now reaches only through its own page gets each first letter still waiting for it as a form sheet,
      # so no letter is left addressed to nobody.
      state['requests'].each_value do |request|
        broker = found[request['broker']]
        if broker && Util.blank?(broker['email']) && Util.present?(Addresses.form_url(broker)) && request['state'] == 'draft' && request['via'] != 'form'
          request.delete('draft')
          request.merge!('via' => 'form', 'subject' => Laws::LAW_NAME[request['law']] + ' [' + request['ref'] + ']',
                         'body' => Templates.form_text(Person.need_profile(state), request['law'], request['ref'], request['broker']))
          Records.log(request, 'The list now gives only their form: written as a form sheet.')
        elsif broker && Util.present?(broker['email']) && request['state'] == 'draft' &&
              (old_addresses[request['broker']] != broker['email'] || old_subjects[request['broker']] != broker['request_subject'])
          profile = Person.for_broker(Person.need_profile(state), broker)
          if request['via'] == 'form'
            # Only a first, unsent form can switch to a newly published address. A broker may have
            # explicitly sent someone to a form after a letter, and a submitted form needs no second copy.
            next if Util.present?(request['sent_at']) || old_addresses[request['broker']] != '' || (state['skip'] || []).include?(request['broker']) ||
                    app?(request['broker']) || (Util.present?(broker['business']) && Util.blank?(state['business'])) ||
                    !broker.fetch('only', Laws::PLACES.keys).include?(profile['place'])

            subject, body = Templates.first_letter(profile, broker, request['law'], request['ref'])
            request['draft'] = Outbound.write_draft(profile, broker['email'], subject, body, request['ref'], 'request')
            request.merge!('subject' => subject, 'body' => body)
            request.delete('via')
            Records.log(request, 'The broker now accepts email. Replaced the unsent form with a letter.')
            next
          end
          if Util.blank?(request['sent_at']) && old_subjects[request['broker']] != broker['request_subject']
            request['subject'] = Templates.first_letter(profile, broker, request['law'], request['ref'])[0]
          end
          request['draft'] = Outbound.write_draft(profile, broker['email'], request['subject'], request['body'], request['ref'], 'request')
        end
      end
      { 'in_registry' => found.size, 'new' => added, 'with_email' => found.values.count { |b| Util.present?(b['email']) } }
    end

    # Get the broker list: live from every registry, with the copy shipped with this tool standing in for any
    # registry that cannot be reached.
    def load_brokers(state)
      shipped = Registry.bundled_list.exist? ? JSON.parse(File.read(Registry.bundled_list, encoding: 'UTF-8')) : {}
      data, problems = Registry.gather(shipped, conditional: false)
      found = Registry.usable(data['brokers'])
      raise Errors::Oops, 'Could not reach any registry and there is no bundled list. Check your connection and try again.' if found.empty?

      live = Registry::SOURCES.select { |source| Util.present?(source['url']) }
      where = problems.size < live.size ? 'the live registry and the list shipped with this tool' : 'the list shipped with this tool'
      taken = take(state, found)
      gone = data['brokers'].select { |_, broker| Util.present?(broker['same_as']) }.transform_values { |broker| broker['same_as'] }
      (Registry.corrections['left_out'] || {}).each_key { |key| gone[key] = '' unless gone.key?(key) }
      dropped = forget(state, gone)
      unwanted_business(state) # a company the list now marks as a seller of work contacts: its unsent first letter goes, unless turned on
      unwanted_apps(state) # when avoiding all app-* platforms, any unsent draft or form for one is discarded on refresh
      taken.merge('dropped' => dropped, 'from' => where)
    end

    # Issue 104: your copy of the list is what letters are written from and sent to, and only "brokers" and "auto" used
    # to bring it up to date. Someone who updated the tool and went on with "letters" and "send" kept writing to addresses
    # the new lists had found dead. Now the copy is brought up to date first, whenever outdated() says so.
    def keep_current(state)
      if outdated(state)
        begin
          load_brokers(state)
        rescue StandardError # the copy you have still works, and the next run tries again
          nil
        end
      end
      state
    end

    # Whether your copy of the list must be brought up to date before this run uses it. Bringing it up to date
    # downloads California's registry again (the other lists come with the tool), so it costs a few seconds and a
    # connection. state['lists'] is Registry.shipped as it was when the copy was last brought up to date, if ever:
    # a copy made by a version older than this fix has none. state['brokers'] is empty before the first list, and holds
    # only keys starting 'me-' when the person added brokers by hand ("add") and never loaded the list.
    def outdated(state)
      # After a change of lists only, never on a timer: corrections (a dead address and its replacement, a company left out)
      # live in more_brokers.json and arrive only with the tool, and "brokers" or "auto" fetch California's registry whenever asked.
      state['brokers'].keys.any? { |key| !key.start_with?('me-') } && state['lists'] != Registry.shipped
    end

    # A company found to be one already listed, or left out on purpose, after your copy of the list was made leaves
    # your copy too, so it is not written to twice. A letter for it not yet sent is thrown away. One that already went out
    # keeps the broker's record, for its replies, and marks the company it is one with as asked.
    def forget(state, gone)
      dropped = 0
      gone.sort.each do |key, same|
        next unless state['brokers'].key?(key)

        state['requests'].select { |_, r| r['broker'] == key && r['state'] == 'draft' && Util.blank?(r['sent_at']) }.each_key { |ref| state['requests'].delete(ref) }
        if state['requests'].values.any? { |r| r['broker'] == key }
          state['brokers'][key]['same_as'] = same if Util.present?(same)
        else
          state['brokers'].delete(key)
          dropped += 1
        end
      end
      dropped
    end

    # A company on no list. One an AI assistant adds is `unseen`: its letter carries your name, email and city to an address
    # nobody has checked, so the tool never sends it on its own. It waits on your send page, where you see the address and
    # press send yourself; adding the same address yourself ("add") says you have seen it.
    def add_broker(state, name, email, website = '', by_assistant: false)
      name, email = Util.squash(Addresses.printable(name))[0, 200], Addresses.clean_email(email)
      raise Errors::Oops, 'A broker needs a name and a privacy email address.' if name.empty? || email.empty?

      unless by_assistant
        state['brokers'].each do |key, broker|
          if broker['unseen'] && broker['email'] == email
            broker.delete('unseen')
            return key
          end
        end
      end
      key = 'me-' + SecureRandom.hex(4)
      state['brokers'][key] = { 'name' => name, 'email' => email, 'website' => website.to_s.strip, 'rights_url' => '', 'source' => by_assistant ? 'added by an assistant' : 'added by you' }
      state['brokers'][key]['unseen'] = true if by_assistant
      key
    end

    APP_PLATFORMS = 'Social media, shops and big tech (entries starting "app-", such as X (Twitter), Discord and Spotify) ' \
                    'are platforms where you may hold an account, not data brokers. Normally they are written to only when you name ' \
                    'one with --match. Turn app emails off to stop new letters and forms to every app-* entry (even with --match) and ' \
                    'discard unsent app-* drafts; requests already sent carry on. Their privacy, data download and account deletion links ' \
                    'stay available under "apps".'

    def app?(key)
      key.to_s.start_with?('app-')
    end

    def apps_avoided(state)
      Util.present?(state['avoid_apps'])
    end

    # When app-* platforms are avoided, discard only unsent first-letter drafts and form sheets for them.
    # Requests that already went out (and any queued answers or reminders for them) carry on.
    def unwanted_apps(state)
      return 0 unless apps_avoided(state)

      gone = (state['requests'] || {}).select { |_, r| app?(r['broker']) && Util.blank?(r['sent_at']) && %w[draft form form_blocked].include?(r['state']) }.keys
      gone.each { |ref| state['requests'].delete(ref) }
      gone.size
    end

    # Say whether app-* platforms are avoided, or turn avoiding all app-* emails and forms on or off.
    def app_policy(state, avoid = nil)
      state['avoid_apps'] = avoid ? true : false unless avoid.nil?
      removed = avoid == true ? unwanted_apps(state) : 0
      brokers = state['brokers'] || {}
      platforms = brokers.count { |k, b| app?(k) && Util.blank?(b['same_as']) }
      with_email = brokers.count { |k, b| app?(k) && Util.blank?(b['same_as']) && Util.present?(b['email']) }
      { 'avoid_apps' => apps_avoided(state), 'written_to' => !apps_avoided(state), 'platforms' => platforms, 'with_email' => with_email,
        'removed_drafts' => removed, 'what' => APP_PLATFORMS }
    end

    # Social media, shops and big tech. Nothing is ever written to one of these unless you name it: letters --match NAME.
    # That letter leaves your account alone. With --everything it asks for all of it, account included; download your data first.
    # When avoid_apps is enabled, all app-* entries are excluded from letters and forms even if named.
    def apps(state, text = '')
      avoided = apps_avoided(state)
      want = text.to_s.strip.downcase
      Util.stable_sort(state['brokers']) { |(_, b)| b['name'].downcase }.select { |key, b| app?(key) && b['name'].downcase.include?(want) }.map do |_, b|
        letter = if avoided then 'excluded (app-* emails are off; use their page, or run "apps on" to allow)'
                 elsif Util.present?(b['email']) then 'letters --match "' + b['name'] + '"'
                 else 'they publish no privacy email; use their page'
                 end
        { 'name' => b['name'], 'letter' => letter, 'their_privacy_page' => Addresses.form_url(b),
          'download_your_data_first' => b.fetch('export_url', ''), 'close_your_account_yourself' => b.fetch('delete_url', '') }
      end
    end

    # Look through the list by name, so you can see who is on it before you write to anyone.
    def find_brokers(state, text = '', limit = 50)
      skipped, want = state['skip'] || [], text.to_s.strip.downcase
      went = ->(r) { r['state'] != 'draft' || Util.present?(r['sent_at']) }
      # A first letter or form sheet only written still waits on your send or forms page. Sorted, so that a request that
      # went out has the last word for its broker.
      asked = {}
      state['requests'].values.sort_by.with_index { |r, i| [went.call(r) ? 1 : 0, i] }.each do |r|
        asked[r['broker']] = if went.call(r) then 'already asked'
                             elsif r['via'] == 'form' then 'form sheet written, not submitted'
                             else 'letter written, not sent'
                             end
      end
      later = Util.present?(state['business']) ? 'not asked yet' : 'sells work contacts; written to only after "business on"'
      app_status = apps_avoided(state) ? 'platform (app-*); excluded while app emails are off' : 'platform (app-*); written to only when named with --match'
      letters = {} # issue 115: the reference a reply needs, when the broker rewrote the subject line
      state['requests'].values.sort_by.with_index { |r, i| [r['sent_at'] || 0, i] }.each do |r|
        (letters[r['broker']] ||= []) << { 'ref' => r['ref'], 'state' => r['state'], 'sent' => Util.present?(r['sent_at']) ? Clock.day(r['sent_at']) : '', 'theirs' => r.fetch('their_ref', '') }
      end
      found = Util.stable_sort(state['brokers']) { |(_, b)| b['name'].downcase }.select { |_, b| b['name'].downcase.include?(want) }.map do |key, b|
        status = if skipped.include?(key) then 'skipped by you'
                 elsif asked.key?(key) then asked[key]
                 elsif app?(key) then app_status
                 elsif Util.present?(b['business']) then later
                 else 'not asked yet'
                 end
        { 'name' => b['name'], 'email' => b.fetch('email', ''), 'website' => b.fetch('website', ''), 'from' => b.fetch('source', ''),
          'status' => status, 'requests' => letters.fetch(key, []) }
      end
      { 'matching' => found.size, 'brokers' => found.first(limit) }
    end

    WORK_CONTACTS = 'Some companies sell the contact details of people at work: name, job, work email and phone, to sales teams. ' \
                    'They are on the list, but nobody writes to them unless they choose to. Turn it on if a work address of yours could be in such a list.'

    # Companies that sell work contacts (issue #94): say where things stand, or turn letters to them on or off.
    # Turned off, a first letter written for one of them and not yet sent is thrown away, as skip does; one that went out carries on.
    def business(state, on = nil)
      state['business'] = on ? true : false unless on.nil?
      unwanted_business(state) if on == false
      { 'written_to' => Util.present?(state['business']), 'companies' => state['brokers'].values.count { |b| Util.present?(b['business']) && Util.blank?(b['same_as']) }, 'what' => WORK_CONTACTS }
    end

    # Unless the person turned work-contact sellers on, a first letter to one that nobody has seen yet is thrown away:
    # after "business off", and after a list update marks a company already on their list as one. Returns how many.
    def unwanted_business(state)
      return 0 if Util.present?(state['business'])

      gone = state['requests'].select { |_, r| Util.present?((state['brokers'][r['broker']] || {})['business']) && r['state'] == 'draft' && Util.blank?(r['sent_at']) }.keys
      gone.each { |ref| state['requests'].delete(ref) }
      gone.size
    end

    # Leave brokers out. You decide who gets a letter: a broker you skip is never written to, and a letter
    # already written for it but not yet sent is thrown away. Given a request's reference instead: a first letter not yet
    # sent leaves that one broker out the same way; after that, it sets aside only the answer, reminder or notice written
    # for that request and not yet sent, and does not count it as sent. REF:LABEL sets aside one of several.
    def skip_brokers(state, text, undo = false)
      want = text.to_s.strip.downcase
      ref, _, label = want.partition(':')
      request = state['requests'][ref]
      if request && (!label.empty? || request['state'] != 'draft' || Util.present?(request['sent_at']))
        return { 'set_aside' => Records.clear_mail(state, Records.follow_up(state, ref, label, 'skip'), sent: false) }
      end
      raise Errors::Oops, 'Say which brokers: a word from their name.' if want.empty?

      keys = request ? [request['broker']] : state['brokers'].select { |_, b| b['name'].downcase.include?(want) }.keys
      skipped = state['skip'] || []
      skipped = undo ? skipped - keys : skipped | keys
      state['skip'] = skipped.uniq.sort
      unless undo
        state['requests'].select { |_, r| keys.include?(r['broker']) && r['state'] == 'draft' && Util.blank?(r['sent_at']) }.each_key { |r| state['requests'].delete(r) }
        Records.clear_mail(state, ->(item) { state['requests'].key?(item['ref']) && keys.include?(state['requests'][item['ref']]['broker']) }, sent: false)
      end
      { 'brokers' => keys.map { |key| state['brokers'][key]['name'] }.sort, 'skipped_now' => !undo }
    end
  end
end
