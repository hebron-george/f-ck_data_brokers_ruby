# frozen_string_literal: true

require 'securerandom'
require_relative 'clock'
require_relative 'errors'
require_relative 'laws'
require_relative 'outbound'
require_relative 'person'

module FuckDataBrokers
  # One request record: its reference, its log, and the mail queued for it.
  module Records
    module_function

    # Every email waiting to go (first letters, then follow-ups), each to the address the broker list has now: a dead one is never used again.
    def unsent(state)
      avoid = Util.present?(state['avoid_apps'])
      items = state['requests'].values.select do |r|
        r['state'] == 'draft' && r['via'] != 'form' && !(avoid && Util.blank?(r['sent_at']) && r['broker'].start_with?('app-'))
      end.map { |r| { 'ref' => r['ref'], 'label' => 'request', 'subject' => r['subject'], 'body' => r['body'] } }
      broker = ->(item) { state['brokers'][state['requests'][item['ref']]['broker']] }
      follow_ups = (state['mail'] || []).select { |m| state['requests'].key?(m['ref']) }
      (items + follow_ups).select { |item| Util.present?(broker.call(item)['email']) }
                          .map { |item| item.merge('to' => broker.call(item)['email'], 'broker' => broker.call(item)['name']) }
    end

    def mail_label(label)
      label.tr('-', ' ').tr('_', ' ')
    end

    def new_ref
      'req-' + SecureRandom.hex(4)
    end

    def log(request, text)
      (request['log'] ||= []) << Clock.day(Clock.now) + '  ' + text
    end

    def form_waiting(request)
      request['state'] == 'form' || (request['state'] == 'draft' && request['via'] == 'form')
    end

    # Put a follow-up email in the queue and write it as a draft file too.
    def queue(state, profile, broker, ref, label, subject, body)
      draft = Outbound.write_draft(Person.for_broker(profile, broker), broker['email'], subject, body, ref, label)
      (state['mail'] ||= []) << { 'ref' => ref, 'label' => label, 'subject' => subject, 'body' => body }
      draft
    end

    # Take mail off the queue because it went, or set it aside unsent. Mail set aside never counts: an answer in it is
    # not given, a final notice starts no clock, and a reminder may be written again. Mail that went starts its clock now,
    # not when it was written: a broker has its days from the reminder or final notice it got (issue 113).
    def clear_mail(state, match, sent: true)
      done, kept = [], []
      (state['mail'] || []).each do |item|
        request = state['requests'][item['ref']]
        unless match.call(item)
          kept << item
          next
        end
        if request && request['state'] == 'form_followup' && item['label'].start_with?('answer-form_')
          previous = request.delete('form_previous')
          request['state'] = sent ? 'answered' : previous
          if sent && previous == 'form' && Util.blank?(request['reminded'])
            # Before formproblem existed, a redirect replaced the email body with form text.
            # Keep that text if necessary rather than inventing what the original letter said.
            request['body'] = request.key?('email_body') ? request.delete('email_body') : request['body']
            request.delete('via')
          end
        end
        if request && !sent
          kind = item['label'] == 'final-notice' ? 'final_notice' : item['label'].sub('answer-', '')
          request['answers'] = request['answers'].reject { |k| k == kind }
          request.delete({ 'final_notice' => 'notice_due', 'reminder' => 'reminded' }.fetch(kind, ''))
        elsif request && item['label'] == 'reminder'
          request['reminded'] = Clock.now
        elsif request && item['label'] == 'final-notice'
          request['notice_due'] = Clock.now + Laws::NOTICE_DAYS * Clock::DAY
        end
        log(request, mail_label(item['label']).capitalize + (sent ? ' sent.' : ' set aside, not sent.')) if request
        done << item['ref'] + ' (' + item['label'] + ')'
      end
      state['mail'] = kept
      done
    end

    # The follow-ups waiting to go under a request's reference, or the one LABEL names, as a match for clear_mail. The
    # send page shows each as its own email, so when several wait under one reference the label must say which: the
    # reference alone would take them all, and an email that did not go would be recorded as sent or set aside.
    def follow_up(state, ref, label, command)
      waiting = (state['mail'] || []).select { |item| item['ref'] == ref }.map { |item| item['label'] }
      if label.empty? && waiting.size > 1
        raise Errors::Oops, ref + ' has ' + waiting.size.to_s + ' emails waiting: ' + waiting.join(', ') + '. Nothing was changed. ' \
                            'Say which one, for example: ' + command + ' ' + ref + ':' + waiting[0]
      end
      ->(item) { item['ref'] == ref && ['', item['label']].include?(label) }
    end
  end
end
