# frozen_string_literal: true

require_relative 'clock'
require_relative 'errors'
require_relative 'laws'
require_relative 'person'

module FuckDataBrokers
  # The letters: first requests, reminders, answers to excuses and the final notice.
  module Templates
    module_function

    def details(profile)
      location = where(profile)
      emails = Person.lookup_emails(profile)
      ['  Full legal name: ' + profile['name'], '  Email address: ' + emails[0]] +
        emails[1..].map { |address| '  Other email address: ' + address } +
        (location.empty? ? [] : ['  Location (no street address): ' + location])
    end

    def where(profile)
      %w[city region country].map { |key| profile[key] }.select { |value| Util.present?(value) }.join(', ')
    end

    BROKER_ASK = 'This request covers all records you hold about me, not just a single listing. Please locate only records matching me and the details below; do not affect people who share my name. Delete matching personal information, opt me out of its sale or sharing, and keep only the minimum suppression record needed to prevent re-listing. If you hold no matching record, please confirm that.'
    # A platform is not a broker: you probably hold an account there. By default the letter leaves the account alone.
    APP_KEEP = 'I am limiting this request. I hold or may hold an account with you, and I am not asking you to close it or to delete what I keep in it. Please apply the request above to the personal information you hold about me outside that account, such as information obtained from other companies, from other websites and apps, or from other people, and to any sale, sharing or use of my personal information for targeted advertising. If you hold nothing of that kind, please confirm that.'
    APP_ALL = 'This request covers everything: any account registered to the email address below, everything in it, and any other personal information you hold about me. I understand that this closes the account and cannot be undone. If you need me to confirm it from inside the account, tell me how.'

    def first_letter(profile, broker, law, ref, everything = nil)
      subject = Util.pick(broker['request_subject'], Laws::LAW_NAME[law] + ' from ' + profile['name']) + ' [' + ref + ']'
      note = Person.reply_only_note(profile)
      body = [
        'To the privacy contact at ' + broker['name'] + ',',
        'I am ' + profile['name'] + '. This is my own request about my own personal information.',
        Laws.request_text(law),
        everything.nil? ? BROKER_ASK : everything ? APP_ALL : APP_KEEP,
        "Details, provided only so that you can locate my records:\n" + details(profile).join("\n"),
        *(note.empty? ? [] : [note]),
        'Please reply to this address with confirmation of the action taken and the date it was completed, or the specific reason any part of this request is declined. Please do not use these details for any purpose other than processing this request.',
        'Reference ' + ref + '.',
        profile['name']
      ].join("\n\n")
      [subject, body]
    end

    def reminder_letter(profile, broker, _law, request)
      days = [1, (Clock.now - request['sent_at']) / Clock::DAY].max
      ['Re: ' + request['subject'], [
        'To the privacy contact at ' + broker['name'] + ',',
        'I sent you a privacy request on ' + Clock.day(request['sent_at']) + ' (reference ' + request['ref'] + '). That was ' + days.to_s + ' days ago' +
          (request['state'] == 'sent' ? ' and I have no answer.' : ', and you have not confirmed that it was carried out.'),
        'Please act on it now and confirm the action taken and the date, or state the specific reason any part is declined. If you hold no record matching the details in that request, a reply saying so settles it.',
        profile['name']
      ].join("\n\n")]
    end

    ANSWERS = {
      'form_broken' => 'I could not complete your form or open the verification link. Please send a working link or tell me how to complete this request by email. Please keep the original request open.',
      'form_details' => 'Your form requires additional personal information that I do not wish to provide. Please use the details in my original request and the information you already hold. If you need another way to verify the request, please offer one by email and explain what is necessary.',
      'use_form' => 'You have directed this request to your web form or portal. I made it in writing to this address, which you publish for privacy matters. Please act on it using the details in my original request and the information you hold. If you will not accept a request by email, reply stating the legal requirement you rely on.',
      'wants_id' => 'You have asked for an identity document. I do not agree to send one. Please verify this request from the details already provided and the information you hold. At the least, act on it as a request to stop publishing, selling and sharing the personal information that matches those details; that part discloses nothing to the requester. If you will not act without a document, reply stating the specific legal requirement you rely on.',
      'wants_details' => 'You have asked for more details. The details in my original request are the ones I am providing. Please act on them, or reply stating which single further detail is strictly necessary and why.',
      'refused' => 'You have declined this request. Please act on it at least as a request to stop publishing, selling and sharing the personal information that matches the details I provided. If you will not, reply stating the specific legal requirement you rely on.'
    }.freeze
    CCPA_OPT_OUT = "California's regulations (11 CCR section 7026) do not allow a business to require a verifiable consumer request for an opt-out of sale or sharing."

    def answer_letter(profile, broker, law, request, kind)
      parts = ['To the privacy contact at ' + broker['name'] + ',', '', 'This concerns my privacy request ' + request['ref'] + ' of ' + Clock.day(request['sent_at']) + '.', '', ANSWERS[kind]]
      parts += ['', CCPA_OPT_OUT] if law == 'ccpa' && %w[wants_id refused].include?(kind)
      ['Re: ' + request['subject'], (parts + ['', profile['name']]).join("\n")]
    end

    # A follow-up to a confirmation that named only some of the addresses: it names only the ones left out.
    def partial_letter(profile, broker, request, kind, missing)
      said = { 'done' => 'confirmed that it was carried out', 'no_record' => 'said you hold no record' }.fetch(kind)
      those = missing.size < 3 ? missing.join(' and ') : missing[0...-1].join(', ') + ' and ' + missing[-1]
      one = missing.size == 1
      ['Re: ' + request['subject'], [
        'To the privacy contact at ' + broker['name'] + ',', '',
        'This concerns my privacy request ' + request['ref'] + ' of ' + Clock.day(request['sent_at']) + '.', '',
        'You ' + said + ' for some of the email addresses I gave you, but not for ' + (one ? 'this one' : 'these') + ': ' + those + '. ' \
        'My request covers every address in it. Please apply it to ' + (one ? 'that address' : 'those addresses') + ' too and confirm, ' \
        'or confirm that you hold no record under ' + (one ? 'it' : 'them') + '.', '',
        profile['name']
      ].join("\n")]
    end

    def final_notice(profile, broker, law, request)
      regulator = Laws::REGULATOR[law][0]
      raise Errors::Oops, Laws::REGULATOR[law][1] if regulator.empty?

      deadline = Clock.day(Clock.now + Laws::NOTICE_DAYS * Clock::DAY)
      ['Re: ' + request['subject'], [
        'To the privacy contact at ' + broker['name'] + ',',
        'This concerns my privacy request ' + request['ref'] + ' of ' + Clock.day(request['sent_at']) + '. You have declined it again.',
        'I would like to settle this with you directly. Please act on the request, or reply with a way to verify it that I can complete by email, by ' + deadline + '.',
        'If the request is still refused after that date, I will file a complaint about this refusal with ' + regulator + ' and will include this request and your replies.',
        'If you hold no record matching the details I provided, a reply saying so settles this request.',
        profile['name']
      ].join("\n\n")]
    end

    def form_text(profile, law, ref, key = '')
      if key == 'more-serasa'
        return 'Sign in and use section 2 of the preferences page. Choose “Quero interromper” to stop ' \
               'sharing and processing for targeted offers, then confirm. “Quero retomar” restarts it. ' \
               'This choice leaves your credit records alone.'
      end
      if key == 'more-marknadsinformation-analys-mia-ab'
        return 'Use the section “Registerutdrag och DM-spärr” for marketing suppression. ' \
               'The operator asks for Swedish identity details. Review its contact options yourself ' \
               'and keep your personal identity number out of this tool.'
      end
      Laws.request_text(law) + ' Please locate only records matching me; do not affect people who share my name. Reference ' + ref + '. ' + profile['name']
    end

    ID_WALL = 'Your web form will not accept this request without a government identity document, which I do not agree to provide. This letter is my request, made in writing to the address you publish for privacy matters.'

    # A first letter that goes by email because the broker's form demanded ID says why, just before its reference.
    def with_id_wall(body, ref)
      body.gsub("\n\nReference " + ref + '.') { "\n\n" + ID_WALL + "\n\nReference " + ref + '.' }
    end
  end
end
