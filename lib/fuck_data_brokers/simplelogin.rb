# frozen_string_literal: true

require 'json'
require_relative 'addresses'
require_relative 'errors'
require_relative 'mailapi'
require_relative 'person'
require_relative 'storage'

module FuckDataBrokers
  # SimpleLogin turns a broker contact into a reverse alias at send time only.
  module SimpleLogin
    module_function

    def configure(state, choice)
      if choice == 'off'
        state.delete('simplelogin')
        puts 'SimpleLogin is off. Future direct mail uses your normal sender.'
        return
      end
      profile = Person.need_profile(state)
      raise Errors::Oops, 'Clear the catch-all domain in setup before enabling SimpleLogin.' if Util.present?(profile['alias_domain'])
      raise Errors::Oops, 'Use setup --simplelogin auto, a numeric alias ID, or off.' if choice != 'auto' && !choice.match?(/\A[1-9][0-9]{0,17}\z/)

      state['simplelogin'] = { 'mailbox' => profile['email'], 'choice' => choice }
      puts 'SimpleLogin is on for send and auto --send. Set FDB_SIMPLELOGIN_API_KEY before sending. ' \
           'SimpleLogin receives the broker address and relays the letter. Manual drafts still go directly to the broker.'
      puts 'Your first mailbox is listed in the letter for lookup. Mark it reply-only in setup to leave it out.' unless profile['reply_only']
    end

    def api(path, payload = nil)
      token = ENV['FDB_SIMPLELOGIN_API_KEY']
      raise Errors::Oops, 'SimpleLogin is on. Set FDB_SIMPLELOGIN_API_KEY before sending. No direct mail was attempted.' if token.nil? || token.empty?

      MailAPI.request('app.simplelogin.io', '/api/' + path, { 'Authentication' => token, 'Content-Type' => 'application/json' },
                      payload.nil? ? nil : JSON.generate(payload), expect: [200, 201])
    end

    def plain(value)
      value.is_a?(String) && !value.empty? && Addresses.clean_email(value) == value.downcase && Util.present?(Addresses.plain_domain(value))
    end

    def route(state, item)
      config = state['simplelogin']
      return item if Util.blank?(config)

      profile = state['profile']
      mailbox = profile['email']
      if mailbox.downcase != config['mailbox'].downcase || Util.present?(profile['alias_domain'])
        raise Errors::Oops, 'Your sender changed. Configure SimpleLogin again before sending.'
      end

      request = state['requests'][item['ref']]
      broker = request['broker']
      known = config['choice'] == 'auto' ? (state['simplelogin_aliases'] || {}).fetch(broker, {}) : {}
      number = Util.present?(known['id']) ? known['id'] : (config['choice'] == 'auto' ? nil : config['choice'].to_i)
      raise Errors::Oops, 'Invalid saved SimpleLogin alias ID.' if !number.nil? && (!number.is_a?(Integer) || number <= 0)

      alias_data = number ? api('aliases/' + number.to_s) : api('alias/random/new', {})
      forward = Util.pick(alias_data['mailboxes'], [alias_data['mailbox']])
      source = alias_data['email']
      if !plain(source) || alias_data['enabled'] != true || !alias_data['id'].is_a?(Integer) || alias_data['id'] <= 0 ||
         (number && number != alias_data['id']) || (known.any? && known['email'] != source) ||
         !forward.is_a?(Array) || forward.size != 1 || !forward[0].is_a?(Hash) || forward[0]['email'].to_s.downcase != mailbox.downcase
        raise Errors::Oops, 'SimpleLogin must return an enabled alias forwarding only to your configured mailbox. Check the alias and default mailbox.'
      end

      unless number
        # Persist before asking for a contact, so retrying a failed send reuses this broker's identity.
        (state['simplelogin_aliases'] ||= {})[broker] = { 'id' => alias_data['id'], 'email' => source }
        Storage.save(state)
      end
      contact = api('aliases/' + alias_data['id'].to_s + '/contacts', { 'contact' => item['to'] })
      reverse = contact['reverse_alias_address']
      if !plain(reverse) || Addresses.sender(contact['contact']) != item['to'].downcase ||
         Util.present?(contact['block_forward']) || [item['to'].downcase, mailbox.downcase, source.downcase].include?(reverse.downcase)
        raise Errors::Oops, 'SimpleLogin did not return a usable reverse alias for this broker. The letter is still queued.'
      end

      body = item['body']
      if profile['reply_only']
        body = body.gsub(Person.reply_only_note(profile)) { Person.reply_only_note(profile.merge('email' => source)) }
        raise Errors::Oops, 'This letter contains your reply-only mailbox. Review it before sending.' if body.downcase.include?(mailbox.downcase)
      end
      item.merge('sender' => mailbox, 'to' => reverse, 'body' => body, 'relay' => true)
    end
  end
end
