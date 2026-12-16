# frozen_string_literal: true

# Reading replies: what an excuse means, what to answer, and rules people teach it.
RSpec.describe 'replies' do
  Oops = FDB::Errors::Oops unless defined?(Oops)

  def classify(text, learned = []) = FDB::Replies.classify(text, learned)
  def read(ref, text) = FDB::Replies.read_reply(state, ref, text)

  def expect_kinds(cases)
    cases.each { |text, kind| expect(classify(text)).to eq(kind), text }
  end

  def expect_all(texts, kind)
    texts.each { |text| expect(classify(text)).to eq(kind), text }
  end

  def expect_none(texts, *kinds)
    texts.each { |text| expect(kinds).not_to include(classify(text)), text }
  end

  # textwrap.wrap: words to lines of at most `width` characters.
  def wrap(paragraph, width)
    paragraph.split.each_with_object([]) do |word, lines|
      if lines.empty? || lines.last.length + 1 + word.length > width then lines << word.dup
      else lines.last << ' ' << word
      end
    end
  end

  it 'reads OpenPeopleSearch, which still accepts opt-outs after discontinuing search' do
    person
    FDB::Registry.more_list = FDB::Storage::DATA.join('more_brokers.json')
    key = 'more-openpeoplesearch'
    entry = FDB::Registry.read_more[key]
    expect(entry['rights_url']).to eq('https://openpeoplesearch.com/Consumer')
    FDB::Roster.take(state, { key => entry })
    sheet = FDB::Tracker.prepare_forms(state, 10, 'OpenPeopleSearch')[0]
    result = read(sheet['ref'], "OPT-OUT SUCCESS!\nYour data has been blocked from future sharing!")
    expect([result['kind'], sheet['state'], result['answer']]).to eq(['suppressed', 'suppressed', nil])
    expect(FDB::Records.form_waiting(sheet)).to be_falsey
    sheet['due_at'] = 1
    expect(FDB::Tracker.status(state)['by_state']).to eq({ 'opted out, deletion unconfirmed' => 1 })
    expect(FDB::Tracker.status(state)['overdue']).to eq(0)
    expect(FDB::Tracker.chase(state)['reminders']).to be_empty
    later = read(sheet['ref'], 'Please submit your request through our privacy portal.')
    expect([sheet['state'], later['answer']]).to eq(['suppressed', nil])
    read(sheet['ref'], 'We have deleted your information.')
    expect(sheet['state']).to eq('done')
  end

  it 'leaves a deletion letter open after suppression, and never undoes a deletion' do
    request = sent_request
    request['due_at'] = 1
    read(request['ref'], 'Your data has been blocked from future sharing.')
    expect(request['state']).to eq('suppressed')
    expect(FDB::Tracker.status(state)['overdue']).to eq(1)
    expect(FDB::Tracker.chase(state)['reminders']).not_to be_empty
    read(request['ref'], 'We have deleted your data and opted you out.')
    expect(request['state']).to eq('done')
    read(request['ref'], 'Opt-out successful!')
    expect(request['state']).to eq('done')
    expect(FDB::Records.unsent(state)).to be_empty
  end

  it 'reads only an affirmative opt-out as suppression' do
    expect_all(['Thank you for your request. Your data has been blocked from future sharing.',
                "Re: deletion request\nYour opt-out request has been processed.", 'Your data has been suppressed.', 'Your request is complete. We have opted you out.',
                'Your personal information was blocked from future sharing.', 'OPT OUT SUCCESS!'], 'suppressed')
    expect_none(['Your data has not been blocked from future sharing.', 'If your data has been blocked from future sharing, contact us.',
                 'We are checking whether your record has been opted out.', 'Your data has been blocked from future sharing?',
                 'Your data has been blocked from future sharing only if you have completed verification.',
                 'We cannot confirm your record has been opted out.', 'Opt-out success rate is low.',
                 'You have been opted out of the sale of your information only if you have verified.',
                 'You have been opted out of the sale of your personal information?',
                 'Opt-out success! Click the link to confirm.', 'Your opt-out is pending.',
                 'We will send you a message once your data has been suppressed.', 'Your opt-out was not successful.'], 'suppressed', 'done')
  end

  it 'reads replies for what they mean' do
    expect_kinds(
      'Your information has been deleted from our systems.' => 'done',
      'We have removed your records and opted you out of future sales.' => 'done',
      'We were unable to locate any records matching the information provided.' => 'no_record',
      'To proceed, please send a copy of your government-issued photo ID.' => 'wants_id',
      'Please submit your request through our privacy portal.' => 'use_form',
      'This mailbox does not accept privacy requests by email.' => 'use_form',
      'We need additional information to locate your record.' => 'wants_details',
      'We are unable to process your request.' => 'refused',
      'Your request has been denied.' => 'refused',
      'Thank you for contacting us. We have received your request. Ticket 48213.' => 'received',
      'Greetings from the support team.' => 'unclear',
      # Replies that were once misread. A wrong "no record" would close a request that is still open.
      'We do not have sufficient information to verify your identity. Please provide additional information.' => 'wants_details',
      'Your data will be deleted within 45 days.' => 'received',
      'Your request cannot be completed at this time.' => 'refused',
      'We have not deleted your data because we could not verify you.' => 'refused',
      'Unfortunately your information cannot be removed.' => 'refused',
      'We have no record of you in our systems.' => 'no_record',
      'We do not hold any personal information about you.' => 'no_record',
      'To opt out, please visit https://example.com/optout' => 'use_form',
      'Please click the link below to verify your email address and confirm your request.' => 'click_link',
      'Your information has been deleted. If you need additional information, contact us.' => 'done',
      # Something that will happen later, or is not needed, is not what the reply says now.
      'We will be in touch once all necessary actions have been completed.' => 'received',
      'We will contact you if we need any additional information.' => 'received',
      'You do not need to fill in the opt-out form.' => 'unclear',
      'It has not been completed yet. Our team will email you when it is done.' => 'received',
      # ... and the rest of a reply still counts.
      'After review, your information has been deleted.' => 'done',
      'If you want us to proceed, please send a copy of your passport.' => 'wants_id',
      'Once you provide additional information, we will continue.' => 'wants_details',
      'If you would like us to proceed please provide additional information so we can locate you.' => 'wants_details',
      'You do not need to call us. Please submit your request through our privacy portal.' => 'use_form'
    )
    expect(FDB::Replies::MEANING.keys.to_set).to eq(FDB::Replies::REPLY_RULES.map(&:first).to_set | ['unclear'].to_set)
  end

  it 'reads real replies that were misread' do
    # An acknowledgement that was read as "done", which would have closed the request and stopped the reminders.
    acknowledgement = "Hi, Thank you for contacting us. We're writing to confirm that we have received your privacy request and have " \
                      'begun processing it in accordance with applicable privacy regulations. Our team is now working on your request, ' \
                      'and we will be in touch if we need any additional information from you or once all necessary actions have been ' \
                      'completed. If you have any questions or need additional assistance, please feel free to contact us. ' \
                      'Reference Code: 0000. Regards, Privacy Officer'
    expect(classify(acknowledgement)).to eq('received')
    # A status update that was read as "use our form", though it says the form is not needed.
    status = 'Thank you for following up, and we apologize for the delay in getting back to you. Here is where your request ' \
             'stands. The deletion request we submitted for you on November 26 is on file with our Data Privacy team under ' \
             'reference #0000. It has not been completed yet, so your information can still appear on our site until it is. ' \
             'You do not need to submit another request or fill in the opt-out form. The request on file covers it. Our Data ' \
             'Privacy team will email you directly once it is completed, or if they need anything more from you to verify the ' \
             'request. We are closing this ticket only because your question has been answered. Your removal request itself ' \
             'stays open with the Data Privacy team under reference #0000.'
    expect(classify(status)).to eq('received')
    # An address that is not read for requests, which names the right one after some explanation: read as "use our form".
    moved = 'Hello, Thank you for contacting us. Please note that this mailbox (privacy@broker1.example.com) is not monitored for ' \
            'Data Subject Requests (DSRs). To ensure your request is received and processed promptly, please submit your request ' \
            'through one of the following channels: Data Subject Requests (DSRs) Email: requests@broker1.example.com Web Form: Privacy Center'
    expect(classify(moved)).to eq('moved')
    request = sent_request('california')
    expect(read(request['ref'], moved)['kind']).to eq('moved')
    expect(state['brokers'][request['broker']]['email']).to eq('requests@broker1.example.com'), 'the letter goes to the address they named on their own domain'
    # An autoreply that points to the broker's portal, read as "wants more details" because it offers further details.
    portal = 'THIS EMAIL RESPONSE IS AN AUTOREPLY. Thank you for contacting us. THIS EMAIL INBOX IS NOT MONITORED REGULARLY. ' \
             'IF YOU REQUIRE ACTION, PLEASE DO THE FOLLOWING: To ensure efficient processing of any request please utilize the ' \
             'appropriate link provided below to access our submission portal for the type of request you would like to make. ' \
             'If you would like to make a data deletion request, please click here. If you require further details regarding ' \
             'the type of request you would like to make or for general matters, please visit our Privacy Policy.'
    expect(classify(portal)).to eq('use_form')
    expect_none(['For more information, please see our privacy policy.', 'For further details about our practices, visit our site.'], 'wants_details')
    expect_all(['If you want us to process this request please provide your full address and date of birth.',
                'If you require us to delete your data please provide the email address associated with your account.',
                'For further details on your request we will need your date of birth and postal address.'], 'wants_details') # no comma to stop at, and still a demand
    # Replies from a run of several hundred brokers that were read as "unclear", "done" or "refused".
    # Each is a broker's own wording, trimmed, with names taken out.
    expect_kinds(
      'Privacy requests sent by email are not processed. To opt out of the sale or sharing of your personal information, or to ask us to delete or show you your information, please use one of these two methods.' => 'use_form',
      'This email address is dedicated to customer service inquiries and is not intended for privacy-related requests. We do not accept privacy requests submitted via email.' => 'use_form',
      'We do not accept data requests through email. For data deletion requests you must submit through the privacy portal.' => 'use_form',
      'To complete your request, please use our self-service removal form here.' => 'use_form',
      'If you wish to make a personal information request, please use our Personal Information Request Form. That form is the designated method that we use.' => 'use_form',
      'If you believe we have collected personal data on you, and would like it removed, please complete a request for removal by completing this form.' => 'use_form',
      'In order to help you with your data rights request, you must fill out the following form.' => 'use_form',
      'Please complete this Data Subject Request Form. We cannot process your request until we have received the completed form.' => 'use_form',
      'You can exercise your privacy rights under applicable law, including GDPR, using our Privacy Choices Portal.' => 'use_form',
      'Result. No record was found. We hold no personal data relating to the details you provided.' => 'no_record',
      'A search based on your name, email and phone number has provided no results.' => 'no_record',
      'We do not hold any information associated with your name, email, phone, address or other directly-identifiable information you may have provided.' => 'no_record',
      'We have processed your data request, and we were unable to find any data matching your request in our records as of this date.' => 'no_record',
      'Your privacy request is complete. We did not find your information in our records. We added the contact details you provided to our suppression list.' => 'no_record',
      "Thanks for reaching out! We'll review your request and follow-up if necessary." => 'received',
      'Thanks for getting in touch with us. We aim to get back to all of our customers within 24 hours.' => 'received',
      'Your request has been successfully submitted. Your Request ID is shown below.' => 'received',
      'If you are asking us to delete your personal data, we can confirm that we will delete all personal data associated with your email.' => 'received',
      'If you are a US resident writing about your rights under state privacy laws, you should submit your request using our webforms. More information about our privacy policies can be found at: https://example.com/privacy/.' => 'use_form',
      'To submit a request to opt out, delete, or access personal information, please use our online privacy request form. All other fields are optional, though providing additional identifiers helps us locate and match your information.' => 'use_form',
      'Thank you for submitting our online privacy request form. Your request has been received and will be processed.' => 'received',
      'We have received your request through our online privacy request form. Your personal information has been deleted.' => 'done',
      # And what those wider rules must leave alone: "we could not find you" followed by a demand is still the demand, so it
      # gets its answer; thanks for a form is a receipt; a contact form in a footer is not a demand; a deletion is still done.
      'We were unable to locate any records matching the information you provided. Please provide your date of birth and current address so we can search again.' => 'wants_details',
      'We could not locate any records for you. To proceed, please send a copy of your government-issued ID.' => 'wants_id',
      'We have processed your request. Unfortunately we could not find you; please provide your date of birth.' => 'wants_details',
      'Thank you for completing our request form. Your ticket number is 12345.' => 'received',
      'We have received your request and will respond within 45 days. Please do not reply to this email; for questions please use our contact form.' => 'received',
      'You can use the form on our website or reply to this email, whichever you prefer. We have received your request.' => 'received',
      'We have processed your request. Your data has been deleted. We could not find you on our marketing list.' => 'done',
      # A portal's answer that also asks for "additional information" names its form as the way to give it (issue #55).
      'To process your request we need additional information. You must fill out the following form: Data Rights Request Form.' => 'use_form'
    )
  end

  it 'reads a receipt that warns or invites as neither a refusal nor a demand' do
    # A broker's automatic receipt, trimmed, names taken out: read as "refused" for its warning about not replying.
    receipt = 'We received your privacy request. We received your request regarding information in our systems. This message does ' \
              'not confirm whether we hold any information about you. Verification. To protect people from unauthorized requests, ' \
              'we first confirm that a request is yours. You may receive a separate email asking you to confirm control of the email ' \
              'address, profile, or other identifier you gave us. Please reply within 15 days. If you do not, we will be unable to ' \
              'complete the request, but you are welcome to resubmit at any time. If you did not make this request, you can ignore these emails.'
    expect(classify(receipt)).to eq('received')
    # A support ticket's receipt: read as "wants more details" for inviting more.
    ticket = 'Please type your reply above this line. Hi, We have received your Ticket Request 000000 and we will get back to you after ' \
             'our review has been completed. If you have any additional information or context to add to your request below, feel ' \
             'free to reply to this thread. We will be in touch soon!'
    expect(classify(ticket)).to eq('received')
    expect_none(['If we do not hear from you within 30 days, we cannot process your request.',
                 'Without your reply we will be unable to complete the request.'], 'refused')
    # A refusal is still a refusal, conditional on where you live or not, and so is a request already closed for want of an answer.
    expect_all(['If you do not reside in California, we cannot honor your request.',
                'We cannot process your request. If you do not agree, you may contact our regulator.',
                'Your request was closed without a response from you and cannot be completed.'], 'refused')
    expect(classify('If you have additional information, please provide your date of birth and address.')).to eq('wants_details')
  end

  it 'knows more ways of saying nothing is held' do
    # Brokers' own wording, trimmed, names taken out: read as "unclear" or "received", so the request stayed open.
    expect_all(['In response to your GDPR request: we have checked our systems and the e-mail address provided in your request does not exist in our database. There is nothing to erase.',
                'Please disregard my previous message. After further review, we do not maintain consumer data for anyone outside of the United States. Otherwise, we do not have any of your information on file.',
                "We searched for you and didn't find any records.",
                'We don’t see any profile for you on our site.'], 'no_record') # at a people-search site the profile is the listing
    # ... and what they must leave alone.
    expect_kinds(
      'We do not have any of your information on file yet. Please provide your date of birth so we can search.' => 'wants_details',
      'We did not find any records under that email. Please send a copy of your passport.' => 'wants_id',
      'Your data has been deleted. It no longer exists in our database.' => 'done',
      # No account is not no data: a listing needs no account, and a refusal or a form behind it still counts.
      'We do not see any account associated with your email address, so we cannot verify your identity or process your request.' => 'refused',
      "We don't see any account in your name. Your request has been denied because we only honour requests from account holders." => 'refused',
      "We don't see any account associated with this email. To remove your listing, please use our opt-out page." => 'use_form',
      'Thanks for reaching out! I have looked up your name and both email addresses and don’t see any account on our end.' => 'unclear',
      # Asking you to look is not saying nothing is held, and a reference number that does not exist is not you.
      "Please search our site. If you don't see any records about you, there is nothing for us to remove." => 'unclear',
      'The reference number you quoted does not exist in our system. Please submit your request through our privacy portal.' => 'use_form'
    )
  end

  it 'knows four more ways of saying nothing is held' do
    # Brokers' own wording, trimmed, names taken out: each was read as "unclear" or "received".
    expect_all(['Our DMP does not contain data attached to this personal identifier. To submit a verified request based on other identifiers please complete the flow at our opt-out page.',
                "Hi We don't have any data about you",
                'Hi, we did not identify any personal data connected to the information you provided, so there is nothing to erase and no processing to stop on our side. ' \
                'If you have specific reasons to believe that we hold your data, please send us the details and we will check further.',
                'We searched our records against the identifiers you provided. Based on the information provided, we do not have a record of the consumer identified in your request.'], 'no_record')
    # A record of your request, problems they did not find, or a message that held no data says nothing about what
    # they hold on you. Read as nothing held, each would close a request that is still open.
    expect_none(['We do not have a record of your previous request. Please send it again.',
                 'We do not have a record of you contacting us before.',
                 'This form does not contain any data fields for your address.',
                 'We did not identify any problems with your request, and we will now delete your data within 45 days.',
                 'We did not identify any issues with the form you submitted; your data will be processed within 30 days.',
                 'We could not identify you based on the information you provided.',
                 'The attachment did not contain any personal data about the requester, so we cannot verify you.',
                 'Our system does not contain any information about the request you mention.',
                 'We do not have a record of the consumer request you sent; please submit it through our portal.',
                 'We do not have a record of the individual request you mention.',
                 "We do not have a record of this person's previous request.",
                 'We received your request. Our team did not identify any records yet; the search takes up to 30 days.',
                 'We do not have any information about your request yet; we will respond within 45 days.',
                 'We do not have any data about you yet because your request is still being processed.'], 'no_record')
  end

  it 'reopens nothing with a demand after a deletion or nothing held' do
    # A broker confirmed the deletion, then its autoreply said "not sufficient information" again. Read as a fresh
    # demand, that reopened the request: an answer, then a final notice, then "chase" listed it for a complaint.
    demand = 'Thank you for the privacy request. We do not have sufficient information to complete your request.'
    [['This confirms that we have completed the privacy request. The personal information has been deleted from our systems.', 'done'],
     ['We were unable to locate any records matching the information provided.', 'no_record']].each do |closing, settled|
      request = sent_request('california')
      ref = request['ref']
      expect(read(ref, closing)['kind']).to eq(settled)
      [demand, demand, 'Please submit your request through our privacy portal.'].each do |again|
        result = read(ref, again)
        expect(result['answer']).to be_nil, again
        expect(request['state']).to eq(settled), again
      end
      expect(request['answers']).to eq([])
      expect((state['mail'] || []).map { |item| item['ref'] }).not_to include(ref)
      expect(request['log'].any? { |line| line.include?('changes nothing') }).to be(true)
    end
    # Before a request is closed, a demand is still answered.
    request = sent_request('california')
    expect(read(request['ref'], demand)['answer']).not_to be_nil
  end

  it 'does not read "we did not ask" as asking' do
    # Brokers' own wording, trimmed, names taken out. Each was read as the demand it denies, and got a letter about
    # an ID or details nobody had asked for, then a final notice.
    expect_kinds(
      'Hello, We have not asked for any additional information. We processed and completed your request. We found no record matching the details you provided.' => 'no_record',
      'The portal does not require government-issued identification. Please submit your request through our privacy portal.' => 'use_form',
      "We didn't ask for your passport. Your data has been deleted." => 'done'
    )
    # A broker that quotes the letter back to deny it: whatever it is, it is not a demand for ID.
    quoted = 'Your message also states that we required a government identity document. We do not require government ' \
             'identification to submit a privacy request. Alternatively, the request may be submitted through our Data Rights Portal.'
    expect(classify(quoted)).not_to eq('wants_id')
    # A demand is still a demand, after a denial or without one.
    expect_kinds(
      'We do not require a passport, but please provide your date of birth and address so we can locate you.' => 'wants_details',
      'We do not require a notarized form. To proceed, please send a copy of your government-issued photo ID.' => 'wants_id',
      'We do not require a notarized letter - please send a copy of your government-issued photo ID.' => 'wants_id',
      'We do not require a notarized letter—please send a copy of your government-issued photo ID.' => 'wants_id',
      'We do not ask for much: please send a copy of your government-issued ID.' => 'wants_id',
      'We need additional information to locate your record.' => 'wants_details',
      'We require a copy of your passport.' => 'wants_id'
    )
  end

  it 'reads "for more information see our policy" as a pointer, not a demand' do
    # Brokers' own wording, trimmed, names taken out. Each was read as "wants more details" for a pointer to a
    # policy page, and the broker got an answer and then a final notice about details it never asked for.
    expect_kinds(
      'In order to process your privacy request, please fill out the appropriate form at the link below. We do not accept ' \
      'privacy requests via email. Please see our Privacy Policy for more information.' => 'use_form',
      'Next Steps: 1. Complete the Data Subject Rights Request Form here. Please see the Common Room privacy statement for more information.' => 'use_form',
      'Please submit your privacy request through our online Privacy Web Form. For more information about our privacy practices, ' \
      'please review our privacy policy.' => 'use_form',
      'To opt out, please visit our opt-out page. For further information about the data we process and your rights, please view our privacy policy.' => 'use_form',
      'This message confirms that we received your email. We check that the address you wrote from matches the address your ' \
      'request is about. If the addresses do not match or we need more information, we will reply to you.' => 'received'
    )
    # A demand is still a demand.
    expect_all(['We need more information to locate you. Please see our policy for the details we accept.',
                'For further details on your request we will need your date of birth and postal address.',
                'If you want us to delete it we need additional information to locate you.'], 'wants_details')
  end

  it 'stops a pointer to a page where a demand or a receipt starts' do
    # A receipt that names a form or a portal is still a receipt, and a demand that also points to a page still asks.
    expect_kinds(
      'We have received your request and will complete the removal from our portal within 45 days.' => 'received',
      'Your request is being processed. We aim to complete the review of your request form shortly.' => 'received',
      'Please see the attached form for further details and reply with your date of birth and postal address.' => 'wants_details',
      'For further information to locate you, please provide your postal address so we can review your request.' => 'wants_details',
      'We need to review your request for additional information about your identity: please send your date of birth.' => 'wants_details',
      'To process your request, we need your date of birth and address. Please see our privacy policy for more information.' => 'wants_details',
      'Thank you for your request. If we need your date of birth, we will ask.' => 'received'
    )
  end

  it 'reads "if you would like further information, see our policy" as a pointer too' do
    # A broker's own wording, trimmed, name taken out. It said nothing was held, then pointed to its policy in a long
    # sentence listing every right, and was read as "wants more details": the broker got an answer it never asked for.
    wave = 'Following a verification of our database, we can confirm that we do not hold any personal data relating to you. ' \
           'If you would like further information on how we process personal data, as well as the rights you have when your ' \
           'personal data is processed (right of access, right to object, right to withdraw consent, right to rectification, ' \
           'right to erasure, right to restriction of processing, the right to data portability and the right to lodge a ' \
           'complaint with the Data Protection Authority) and how to exercise them, please refer to our data protection policy.'
    expect(classify(wave)).to eq('no_record')
    expect_none(['If you would like further information on how we process personal data, please refer to our data protection policy.',
                 'If you wish to receive further information about your rights, please visit our privacy notice.'], 'wants_details')
    # A demand is still a demand.
    expect_all(['If you would like us to delete your data we need further information to locate you.',
                'If you would like further information to be removed, please provide your postal address.',
                'If you would like further information to be removed, please provide your postal address and see our policy.',
                'We hold no data about you. If you wish to receive further details, please send your postcode and then consult our policy.',
                'We require additional information before we can act. If you would like to know why, see our policy.'], 'wants_details')
  end

  it 'sends the letter to the privacy address in a list of team addresses' do
    ref = sent_request('california')['ref']
    request = state['requests'][ref]
    broker = state['brokers'][request['broker']]
    d = broker['email'].split('@')[1]
    %w[privacy data-privacy].each do |inbox|
      broker['email'] = 'hello@' + d # the letter went to the general inbox
      request['state'] = 'sent'
      team = "Thanks for reaching out! This inbox ( hello@#{d} ) is not monitored. Please contact the right team below so we can help: " \
             "sales@#{d} - Plans and pricing. billing@#{d} - Invoices. support@#{d} - Technical issues. #{inbox}@#{d} - Privacy questions, " \
             "account deletion, and data deletion requests. legal@#{d} - Contracts."
      result = read(ref, team)
      expect([result['kind'], broker['email']]).to eq(['moved', inbox + '@' + d]), inbox
    end
  end

  it 'does not read "we got it and it is pending" as a refusal' do
    # A refusal refuses; "not yet" and "if we cannot" do not.
    expect_all(['Thank you for contacting us. We have received your request and it is pending processing. If we are unable to verify the request, we will contact you.',
                'Your request has not been declined. It has not been processed yet and is being worked on within the time the law allows.',
                'We received your request. Your data has not been deleted yet; deletion will be completed within 45 days.',
                'We received your request. We are unable to complete your request within 45 days and need an additional 45 days to respond.',
                'Your request is under review and we will write to you when that review ends.'], 'received')
    expect_all(['We cannot process your request.',
                'Your request is denied because we could not verify your identity.',
                'We received your request. After review, it has been declined: this law does not apply to us.',
                'We are unable to honor requests that arrive by email on behalf of someone else.'], 'refused')
  end

  it 'reads a promise as no deletion, and an out-of-office note as no refusal' do
    expect_kinds(
      # Nothing is gone yet: the request stays open and is chased like any other.
      'Your request has been processed and your information will be removed from our systems within 30 days.' => 'received',
      'We have processed your request. If present in our database, your record will be suppressed in the next update.' => 'received',
      # It is gone, and the rest is about backups.
      'Your request has been processed. Your data has been deleted and will be removed from our backups within 90 days.' => 'done',
      # Said plainly, in the past.
      'We deleted your personal information from our systems on 3 December.' => 'done',
      'Your record was removed from our database and suppressed from future files.' => 'done',
      'Your information has now been removed.' => 'done',
      'Your record was not removed.' => 'unclear',
      'We will write to you once your record was removed.' => 'unclear',
      # The sender is away; that says nothing about the request.
      "Auto-Reply: your message\nThank you for your email. We are unable to process requests sent to this mailbox during the holiday closure." => 'received',
      "Automatic reply: Privacy request\nI am out of the office and cannot process email until Monday." => 'received',
      'We are unable to process requests of this kind.' => 'refused',
      # Nothing held, a mailbox that takes no requests, a link with a clock on it, a law for somebody else.
      'Your email address was not found in our system.' => 'no_record',
      'Thank you for your privacy request. Your personal information was not found on our platform.' => 'no_record',
      'We looked for you and your details were not found on our site.' => 'no_record',
      'We searched our records using the details you gave and nothing matched.' => 'no_record',
      'This mailbox does not process privacy requests. Requests are accepted only through our request page or by phone.' => 'use_form',
      'To finish your request, confirm it within 24 hours using the button below, or it will be cancelled.' => 'click_link',
      'These rights apply only to residents of California. Because you live elsewhere, we will not be taking action on your request.' => 'refused'
    )
    expect(FDB::Replies::MEANING['click_link']).to include('expire')
  end

  it 'does not read what may be needed, or what a later email will say, as what happened' do
    # Issue 97: a condition said in the passive was read as a demand, and what a later email will confirm as done.
    expect_kinds(
      'If additional information is needed, we will contact you.' => 'received',
      'You will receive a follow-up confirming the completion of your request, or if additional information is needed to verify your identity, we will reach out to you.' => 'received',
      'If more details are required, we will reach out to you.' => 'received',
      # ... a demand, said plainly or next to a condition, is still one,
      'Please provide additional information to verify your identity.' => 'wants_details',
      'We need additional information. If more details are required, we will ask.' => 'wants_details',
      'If more information is required, please send your date of birth and address.' => 'wants_details',
      # ... and so is a deletion said now, with or without a confirmation still to come.
      'We can confirm that your record has been opted out.' => 'suppressed',
      'Your record has been opted out. We will send you a confirmation email.' => 'suppressed',
      'Your data has been deleted, and you will receive an email confirming this.' => 'done'
    )
    expect_none(['After you verify, we will send you an email confirming that the record you selected has been opted out.',
                 'We will send you an email confirming that your record has been opted out.',
                 "You'll receive an email once we confirm that your information has been removed."], 'done')
  end

  it 'closes a request only on a deletion said plainly' do
    # Issue 111: a wrong close stops the reminders and the complaint, so a denial, a hedge, a promise or a condition
    # is never read as done or as nothing held.
    expect_kinds(
      'We were unable to verify your identity, so no data was deleted.' => 'refused',
      'We cannot confirm that your data has been deleted.' => 'unclear',
      'Your data may have been removed already.' => 'unclear',
      'Your request has been processed. We will delete your data in our next update.' => 'received',
      'If we hold any records, they have been deleted.' => 'unclear',
      'If you were in our database, you have been removed.' => 'unclear',
      'We have processed your opt-out request. We retain your information for other purposes and have not deleted it.' => 'refused',
      'We have no record of receiving your request.' => 'unclear',
      'We did not find any records under this email. We cannot confirm whether we hold information under another email.' => 'unclear',
      'If no records matching your information are found, there is nothing to delete.' => 'unclear',
      # ... while a deletion or an empty search said plainly still closes it, with a condition about something else beside it,
      'We can confirm that your data has been deleted.' => 'done',
      'Your data was deleted, if any existed.' => 'done',
      'If you have any questions, contact us. Your data has been deleted.' => 'done',
      'We could not find any records. If you believe this is wrong, reply to this email.' => 'no_record',
      'We have no record of you in our systems.' => 'no_record',
      # ... and how to ask next time is not the answer to this request (PR 105).
      'Your personal information has been deleted. For any future request, please use our online privacy request form.' => 'done',
      'We have received your request. For future requests, please use our online form.' => 'received'
    )
    # A rule someone taught reads the same words as the built-in rule for its meaning, so it cannot bring a later
    # email's promise back as a deletion, nor close a request a reply says was not deleted.
    taught = [['done', 'has been deleted'], ['no_record', 'any records under this email']]
    expect(classify('Your data has been deleted.', taught)).to eq('done')
    expect(classify('We will send an email confirming that your data has been deleted.', taught)).not_to eq('done')
    expect(classify('Nothing has been deleted yet, and nothing has been deleted from backups.', taught)).to eq('unclear')
    expect(classify('We did not find any records under this email. We cannot confirm whether we hold any under another.', taught)).to eq('unclear')
    # Our own reminder, quoted back by a helpdesk that re-spaced it and curled its quote marks, is still ours: what is
    # left is the broker's words, which say nothing yet.
    request = sent_request('california')
    profile = state['profile']
    broker = state['brokers'][request['broker']]
    reminder = FDB::Templates.reminder_letter(profile, broker, request['law'], request)[1]
    mangled = reminder.split.join(' ').gsub(',', ' ,').gsub("'", '’').gsub('.', ' .')
    theirs = 'Thank you, we are still working on it.'
    left = FDB::Replies.without_our_words(theirs + "\n\n" + mangled, FDB::Replies.our_letters(state, request))
    expect(left).not_to include('no record')
    expect(classify(left)).to eq(classify(theirs))
  end

  it 'reads a sale opt-out alone as no deletion' do
    # Issue 136: the letter asks for both, so a reply that confirms only the "do not sell" part closes nothing, and a
    # list of the request types they processed closes it only when the deletion is among them.
    expect_kinds(
      'Your Do Not Sell request has been processed.' => 'suppressed',
      'We have processed your Do Not Sell request.' => 'suppressed',
      'These are the request types we have processed: 1. Do not sell my personal information' => 'suppressed',
      'These are the request types we processed: 1. Do not sell my personal information' => 'suppressed',
      'You have been opted out of the sale of your personal information.' => 'suppressed',
      'Your Do Not Sell request has not been processed yet.' => 'received',
      'This does not constitute confirmation that your Do Not Sell request has been processed.' => 'received',
      'Your Do Not Sell request has been processed. We will delete your data within 45 days.' => 'received',
      'These are the request types we processed: 1. Delete my personal information' => 'done',
      'These are the request types we have processed: 1. Do not sell my personal information 2. Delete my personal information' => 'done',
      'We have processed your request to delete your data and your do not sell request.' => 'done',
      'Your data has been deleted and you have been opted out of the sale of your information.' => 'done',
      # Hiding a listing does not establish deletion of the underlying data.
      'Your listing has been opted out.' => 'suppressed',
      'We have opted you out.' => 'suppressed'
    )
  end

  it 'reads "have not found" as nothing held unless the search goes on' do
    # Issue 137: "have not found" is read as "did not find" was, but only when what was looked for follows the verb
    # and the sentence does not say the search continues. Read last, so a receipt, a demand or a hedge still wins.
    expect_kinds(
      'We did not find any records matching your details.' => 'no_record',
      'We have not found any records matching your details.' => 'no_record',
      'We have not found information in our databases that matches the details you gave.' => 'no_record',
      'We have not been able to find any records matching your details.' => 'no_record',
      'We were not able to locate any information about you.' => 'no_record',
      'Following a search of our systems, we did not identify any personal data relating to you.' => 'no_record',
      'We have not found a match yet. We will review the remaining data and contact you.' => 'received',
      'We have not found any records. Your request remains open while we check our archive.' => 'received',
      'We have not found any records yet and need more time.' => 'unclear',
      'We have not found any records so far.' => 'unclear',
      'We have not yet found any records.' => 'unclear',
      'At this stage we have not found any records, and the search continues.' => 'unclear',
      'We have not found your request in our records.' => 'unclear',
      'We did not find your request in our records.' => 'unclear',
      'We did not find your email in our inbox. Please resend it.' => 'unclear',
      'We did not find your request, but we did not find any records about you either.' => 'no_record',
      'We have not found any records matching your details. To proceed, please send a copy of your government-issued ID.' => 'wants_id',
      'We have not found any records. We cannot confirm whether we hold information under another email.' => 'unclear',
      # "did not identify" beside a refusal or a demand is the refusal or the demand (issue 138)
      'Your email did not identify any personal data we could match, so we cannot verify you.' => 'refused',
      'Your message did not identify any personal data. Please provide your full name and address.' => 'wants_details',
      'We did not identify any problems with your request and will delete your data.' => 'received'
    )
  end

  it 'closes nothing on an auto-reply that says it confirms nothing' do
    # Issue 138: an auto-responder said the request "has been processed" only to say it does not confirm that.
    expect_kinds(
      'Thank you. This automatic acknowledgement does not constitute confirmation that your request has been processed.' => 'received',
      'This message does not confirm that processing has been completed.' => 'received',
      'This is not a confirmation that your request has been completed.' => 'unclear',
      'Your data has been deleted. This email does not constitute legal advice.' => 'done',
      'Please click on the following link to continue.' => 'click_link',
      'Your data has been deleted. To give feedback, please click on the following link.' => 'done',
      'This mailbox is not a designated channel for data subject requests.' => 'use_form',
      'We do not accept email as a submission method for privacy requests.' => 'use_form',
      'Replies to this automated message are not reviewed.' => 'received',
      'We have your message and are handling it.' => 'received'
    )
  end

  it 'is taught a reply it cannot read once, and reads it from then on' do
    request = sent_request('california')
    odd = 'Your file is now in the purge queue with our vendor.'
    first = read(request['ref'], odd)
    expect(first['kind']).to eq('unclear')
    expect(first['meaning']).to include('teach')
    # What it is taught must be a meaning it knows and plain words that say nothing about the person.
    [%w[nonsense purge\ queue], ['unclear', 'purge queue'], %w[received queue],
     ['received', 'ticket 4471 purge queue'], ['received', 'write to sample@example.com please'], ['received', 'see example.com/optout page']].each do |kind, phrase|
      expect { FDB::Replies.teach(state, kind, phrase) }.to raise_error(Oops), phrase
    end
    # Each refusal says what was wrong, so a phrase that is only too long is not mistaken for one that names someone.
    expect { FDB::Replies.teach(state, 'received', 'please allow sufficient time for our team to verify your identity and process it') }.to raise_error(Oops, /that was 14/)
    expect { FDB::Replies.teach(state, 'received', 'ticket 4471 purge queue') }.to raise_error(Oops, /numbers, addresses and links/)
    expect(FDB::Replies.teach(state, 'received', '  In the PURGE queue ')['share']).to eq(['received: in the purge queue'])
    expect(read(request['ref'], odd)['kind']).to eq('received')
    # Teaching the same words again changes the rule; it does not pile up.
    FDB::Replies.teach(state, 'done', 'in the purge queue')
    expect(FDB::Replies.share(state)).to eq(['done: in the purge queue'])
    # What a person teaches is checked before the built-in rules.
    expect(classify('We have received your request.', [['refused', 'received your request']])).to eq('refused')
    expect(classify(odd)).to eq('unclear')
    expect(FDB::Replies::LEARNED.all? { |rule| rule.size == 2 && FDB::Replies::MEANING.key?(rule[0]) }).to be(true)
  end

  it 'handles a bounce, a moved address, and a broker that said done long ago' do
    request = sent_request('california')
    ref = request['ref']
    broker = state['brokers'][request['broker']]
    domain = broker['email'].split('@')[1]
    # An address somewhere else is never believed, whatever the reply says.
    elsewhere = read(ref, 'This mailbox is no longer monitored. Please write to privacy@somewhere-else.example instead.')
    expect([elsewhere['kind'], request['state'], broker['email'].split('@')[1]]).to eq(['moved', 'sent', domain])
    # An address on the broker's own domain is, and the same letter is ready to go there.
    moved = read(ref, 'Please send your request to dsar@' + domain + ' instead. Thank you.')
    expect([moved['kind'], request['state'], broker['email']]).to eq(['moved', 'draft', 'dsar@' + domain])
    expect(FDB::Records.unsent(state).map { |item| item['ref'] }).to include(ref)
    FDB::Tracker.mark_sent(state, [ref])
    # A bounce is not silence to be chased: the request stops at "their address is dead", or moves to their form.
    bounce = 'Delivery Status Notification (Failure). Address not found. Your message was not delivered. Subject: ' + request['subject']
    expect(classify(bounce)).to eq('bounced')
    # Issue 115: a mail server's bounce for a domain that no longer exists, in the words Postfix and Gmail use.
    expect_all(['Undelivered Mail Returned to Sender', 'Host or domain name not found. Name service error for name=gone.example type=A: Host not found',
                'Delivery to the following recipient failed permanently: privacy@gone.example'], 'bounced')
    expect(read('', bounce)['kind']).to eq('bounced')
    expect(%w[bounced form]).to include(request['state'])
    expect(FDB::Tracker.chase(state)['reminders']).to eq([])
    FDB::Tracker.status(state)
    # A broker that said "done" is left alone for AGAIN_DAYS, then asked again with a new letter.
    request['state'] = 'done'
    expect(FDB::Tracker.prepare(state, 999).map { |r| r['broker'] }).not_to include(request['broker'])
    request['sent_at'] = FDB::Clock.now - (FDB::Tracker::AGAIN_DAYS + 1) * FDB::Clock::DAY
    again = FDB::Tracker.prepare(state, 999).select { |r| r['broker'] == request['broker'] }
    expect(again.size).to eq(1)
    expect(again[0]['ref']).not_to eq(ref)
    expect(FDB::Tracker.prepare(state, 999)).to eq([])
    expect_kinds('Your information has been deleted. Questions? Write to privacy@example.com instead of replying.' => 'done',
                 'This mailbox is not monitored. Please use our web form.' => 'use_form',
                 'We have received your request and will respond within 45 days.' => 'received')
  end

  # broker.com_x.elsewhere.example and broker.com + a Cyrillic а + .elsewhere.example start like the broker's domain,
  # and are someone else's: a "moved" reply naming one once sent the whole letter there.
  it 'never writes to an address that only looks like the broker\'s' do
    request = sent_request
    broker = state['brokers'][request['broker']]
    address = broker['email']
    domain = address.split('@')[1]
    ['privacy@' + domain + '_x.collector.example.net', 'privacy@' + domain + 'а.collector.example.net', 'privacy@' + domain + 'а'].each do |fake|
      found = read(request['ref'], 'This mailbox is no longer monitored. Please send your request to ' + fake + ' instead.')
      expect([found['kind'], broker['email'], request['state']]).to eq(['moved', address, 'sent']), fake
    end
    read(request['ref'], 'This mailbox is no longer monitored. Please send your request to DPO@' + domain.upcase + ' instead.')
    expect([broker['email'], request['state']]).to eq(['dpo@' + domain, 'draft']), 'their own domain is still believed'
  end

  it 'keeps the broker\'s own number for a request beside ours' do
    # Issue 115: brokers stamp their own number on a reply. It is kept on the request, so a follow-up or a complaint
    # can quote it. The first one stays; a later one goes in the log.
    {
      'Ticket #48213: we received your request and will respond within 45 days.' => '48213',
      'Thank you. Your request ID is DSR-10447.' => 'DSR-10447',
      'Your request (12345) has been received and is being reviewed.' => '12345',
      '[#REQ-237981] Re: Your privacy request' => 'REQ-237981',
      'Case Number: 00123456. We will be in touch.' => '00123456'
    }.each { |text, number| expect(FDB::Replies.their_ref(text)).to eq(number), text }
    # Not theirs: our own reference, a date, a code to verify you, a phone line, a request with no number, and a
    # number that is only in what we wrote.
    ['Re: Deletion request req-1a2b3c4d', 'Reference: 2026-12-09', 'Please enter confirmation code 123456.',
     'For your case, call 1-800-PRIVACY.', 'Your request has been received.'].each { |text| expect(FDB::Replies.their_ref(text)).to eq(''), text }
    expect(FDB::Replies.their_ref('Ticket 55555', 'thank you for writing')).to eq('')
    request = sent_request('california')
    ref = request['ref']
    first = read(ref, 'Re: ' + request['subject'] + "\n\nTicket #48213: we received your request.")
    expect([first['their_ref'], request['their_ref']]).to eq(%w[48213 48213])
    read(ref, 'Re: ' + request['subject'] + "\n\nCase 99887 was opened for your request.")
    expect(request['their_ref']).to eq('48213')
    expect(request['log'].any? { |line| line.end_with?('Their reference: 99887.') }).to be(true)
    expect(FDB::Replies.about(state, ref)).to include('their number 48213')
  end

  it 'offers the requests a reply may answer when it lost its reference' do
    # Issue 115: brokers rewrite subject lines, and the reference goes with them. What stays is the broker.
    request = sent_request
    other = FDB::Tracker.prepare(state, 1)[0]
    FDB::Tracker.mark_sent(state, [other['ref']])
    broker = state['brokers'][request['broker']]
    signed = 'From: Privacy Team <privacy@' + broker['email'].split('@')[1] + ">\nSubject: Your privacy request\n\nYour information has been deleted."
    expect(FDB::Replies.maybe_refs(state, signed)).to eq([request['ref']])
    expect { read('', signed) }.to raise_error(Oops) { |error|
      expect(error.message).to include('which request')
      expect(error.message).to include('may answer: ' + request['ref'] + '  ' + broker['name'] + '  sent ')
    }
    expect(request['state']).to eq('sent'), 'nothing is recorded until the person says which'
    # Its name in the letter it quotes counts, as whole words without the legal form; a longer name does not.
    expect(FDB::Replies.maybe_refs(state, 'Dear ' + broker['name'].upcase + " LLC,\n> I am writing about")).to eq([request['ref']])
    expect(FDB::Replies.maybe_refs(state, 'Dear ' + broker['name'] + '9,')).not_to include(request['ref'])
    # Its own mail domain comes before a name that a footer happens to carry.
    footer = signed + "\n\nFollow us: " + state['brokers'][other['broker']]['name']
    expect(FDB::Replies.maybe_refs(state, footer)).to eq([request['ref'], other['ref']])
    # Between two names, a request still open comes before one already closed.
    both = 'Re: ' + broker['name'] + ' and ' + state['brokers'][other['broker']]['name']
    expect(read(request['ref'], 'Your information has been deleted.')['kind']).to eq('done')
    expect(FDB::Replies.maybe_refs(state, both)).to eq([other['ref'], request['ref']])
    # A mail provider's domain says nothing about which company wrote, and a reply naming none offers nothing.
    FDB::Roster.add_broker(state, 'Lister Of People', 'lister@freemail.example')
    lister = FDB::Tracker.prepare(state, 1, 'Lister Of People')[0]
    FDB::Tracker.mark_sent(state, [lister['ref']])
    expect(FDB::Replies.maybe_refs(state, 'From: someone@freemail.example')).to eq([lister['ref']]), 'its own domain, until many share it'
    stub_const('FuckDataBrokers::Inbound::SHARED_MAIL', FDB::Inbound::SHARED_MAIL + ['freemail.example'])
    expect(FDB::Replies.maybe_refs(state, "From: someone@freemail.example\n\nWe have deleted your data.")).to eq([])
    expect(FDB::Replies.maybe_refs(state, 'We have deleted your data.')).to eq([])
    expect { read('', 'We have deleted your data.') }.to raise_error(Oops, /Looking the company up by name/)
  end

  it 'finds a reply\'s own request, and refuses an empty paste' do
    request = sent_request
    other = FDB::Tracker.prepare(state, 1)[0]
    FDB::Tracker.mark_sent(state, [other['ref']])
    result = read('', 'Subject: RE: ' + request['subject'].upcase + "\n\nYour information has been deleted.")
    expect([result['ref'], result['kind']]).to eq([request['ref'], 'done'])
    expect(other['state']).to eq('sent'), 'the other request is untouched'
    expect { read('', 'Your information has been deleted.') }.to raise_error(Oops, /which request/)
    expect { read(other['ref'], "   \n") }.to raise_error(Oops)
    reply = home.join('reply.txt')
    File.write(reply, 'About ' + other['ref'] + ': we found no records matching your details.', encoding: 'UTF-8')
    FDB::Storage.save(state)
    output_of { expect(FDB::CLI.main(['reply', reply.to_s])).to eq(0), 'a file alone is enough' }
    expect(FDB::Storage.load['requests'][other['ref']]['state']).to eq('no_record')
    # Issue 113: a reference given by hand loses to a reply that names only another broker's request: nothing is recorded.
    self.state = FDB::Storage.load
    mixed = 'Subject: RE: ' + state['requests'][request['ref']]['subject'] + "\n\nWe could not verify you, so your request is denied."
    expect { read(other['ref'], mixed) }.to raise_error(Oops, /names #{request['ref']} \(Example Broker 1\), not #{other['ref']}/)
    expect(state['requests'][other['ref']]['state']).to eq('no_record')
    expect(read(request['ref'], mixed)['kind']).to eq('refused'), 'the reference it names is fine'
  end

  it 'keeps UK searches that still need work open' do
    expect_none(['We do not hold you on our database as a customer. Our marketing team is checking its lists.',
                 'This mailbox does not hold any personal data. Your request has been forwarded.',
                 'We have been unable to find your original request in our records.',
                 'Your request has been actioned and your details will be removed within 28 days.',
                 'Here are the request types we processed: 1. Do not sell or share my personal information. Your deletion request is pending identity verification.'], 'done', 'no_record')
    expect(classify('If you believe we hold other information, please provide your postal address and postcode.')).to eq('wants_details')
    expect(classify('This inbox is not checked regularly. We will respond by 5 January.')).not_to eq('use_form')
  end

  it 'reads UK list brokers saying nothing is held in their own words' do
    # Replies to UK GDPR letters from UK marketing-list brokers, trimmed, names taken out. Each was read as "unclear",
    # as "received", or as a demand for details, and a demand read into a closing reply gets an answer and then a
    # final notice sent to a broker that had already complied.
    expect_all(['Thank you for the additional details. We can confirm that we do not hold you on our database.',
                'Based on the information you have provided, I can confirm we do not hold your personal data on our database.',
                'Thank you for providing your postcode. Having completed our searches, we can confirm that we do not hold any matching records. ' \
                'However, we have added your details to our suppression file. Could you please confirm whether you have received anything referencing us?',
                'We have now checked our consumer database using your name and postal address and do not hold any personal data about you.',
                'Thank you for your request. I can see no evidence of PII data processing based on the information supplied.',
                'Following our searches using the information provided, we have been unable to locate any matching personal data to erase.',
                'We have searched our records using the email addresses provided but have been unable to locate any records matching your details. ' \
                'If you would like us to investigate this matter further, please could you provide some additional information about the communication you received?',
                'I have conducted a reasonable search but I am unable to locate any records relating to the details provided. ' \
                'If you believe that we hold other information, please can you provide further information such as your address details.'], 'no_record')
    # Not finding you is not finding nothing, and a list they have not searched is not an empty one.
    expect_none(['We have been unable to identify you from the information provided. Could you please provide your postcode?',
                 'We do not hold consumer email addresses, and a name alone is not enough to identify an individual.',
                 'We have searched our systems but have been unable to identify any matching records. As we mostly deal in postal ' \
                 'marketing, could you please provide your postcode to enable us to conduct further searches?',
                 'We do not hold any information about you on our business database. Our consumer database is postal only. ' \
                 'If you would like us to check it, please send us at least the first line of your address and your postcode.'], 'no_record')
  end

  it 'reads a postal list asking for a postcode as a demand for details' do
    # A UK list broker keys its list on the postal address. Until it has one it has searched nothing.
    expect_all(['We have searched our systems but have been unable to identify any matching records. As we mostly deal in postal ' \
                'marketing, could you please provide your postcode to enable us to conduct further searches?',
                'Would you mind providing your full postal address and postcode please as we master data at an address level.',
                'Our database consists of names and addresses. To be able to confirm if we hold your details and to remove them, ' \
                'we will require your full name, address and postcode.',
                'We do not hold any information about you on our business database. Our consumer database is postal only. ' \
                'If you would like us to check it, please send us at least the first line of your address and your postcode.',
                'If you would like us to proceed please provide additional information so we can locate you.'], 'wants_details')
    # Thanks for details, an offer to look again and a receipt's standing line ask for nothing.
    expect_none(['Thank you for the additional details. We will be in touch.',
                 'Thanks for getting in touch with us. We have given your email a unique reference number. We aim to respond within 7 days. ' \
                 'If you have not already done so, please provide your full name, date of birth and full address as this may help us to resolve your query faster.',
                 'We have placed your details on our suppression list. If we reasonably need further information to confirm your identity, ' \
                 'the month runs from when we receive it.'], 'wants_details')
  end

  it 'reads "actioned" as done, and a receipt naming a form for other addresses as a receipt' do
    expect_all(['Thank you for contacting us and requesting that we stop processing your personal information for future mailings. ' \
                'I can confirm this was actioned on 10/12/2026. Please visit our Privacy Policy for further information about how we process your personal information.',
                'Thank you for submitting your privacy request! Here are the request types we processed: 1. Please delete my personal information'], 'done')
    expect_none(['Your request will be actioned within 28 days.', 'Once your request has been actioned, we will write to you.'], 'done')
    expect(classify('We have received your Deletion request. Please note that each request only covers ONE email address. If you have more than one email ' \
                    'address to submit, please submit an individual request per email using our webform. Otherwise, no action is necessary.')).to eq('received')
    expect(classify('Please submit your request using our webform.')).to eq('use_form')
    expect(classify('THIS EMAIL IS AN AUTOMATED RESPONSE. PLEASE BE AWARE THAT THIS EMAIL INBOX IS NOT CHECKED FREQUENTLY. ' \
                    'To submit a data deletion request, please click on the following link.')).to eq('use_form')
  end

  # Issue 96: the letter went from the send page's Gmail button and nobody told the tool, so the broker's reply was
  # refused with "That letter has not been sent yet". A reply that names the request is proof that it went.
  it 'reads a reply to a letter sent by hand and never recorded' do
    person
    request = FDB::Tracker.prepare(state, 1)[0]
    result = read(request['ref'], 'Thank you for contacting us. We have received your request.')
    expect(result['kind']).to eq('received')
    expect(request['state']).not_to eq('draft'), 'recorded as gone, so it is chased and never offered again'
    expect(FDB::Util.present?(request['sent_at']) && FDB::Util.present?(request['due_at'])).to be(true), 'the clock runs'
    expect(FDB::Records.unsent(state).map { |item| item['ref'] }).not_to include(request['ref'])
    # A letter redrafted to a new address the broker gave went out once already: its next reply is read too.
    moved = sent_request
    broker = state['brokers'][moved['broker']]
    domain = broker['email'].split('@')[1]
    sent_at = moved['sent_at']
    read(moved['ref'], 'This inbox is no longer monitored. Please send your request to dpo@' + domain + ' instead.')
    expect(moved['state']).to eq('draft')
    expect(read(moved['ref'], 'Your information has been deleted.')['kind']).to eq('done')
    expect(moved['sent_at']).to eq(sent_at), 'the day it first went out is kept'
  end

  it 'does not read our own letters quoted back as the broker speaking' do
    FDB::Laws::PLACES.each_key do |place| # every law's letter; the last one's requests are cleared so the fixture's 30 brokers last for any number of places
      state['requests'].clear
      request = sent_request(place)
      profile = state['profile']
      broker = state['brokers'][request['broker']]
      law = request['law']
      ours = { 'request' => request['body'], 'reminder' => FDB::Templates.reminder_letter(profile, broker, law, request)[1], 'id refusal' => FDB::Templates::ID_WALL }
      FDB::Templates::ANSWERS.each_key { |kind| ours['answer to ' + kind] = FDB::Templates.answer_letter(profile, broker, law, request, kind)[1] }
      ours['final notice'] = FDB::Templates.final_notice(profile, broker, law, request)[1] if FDB::Util.present?(FDB::Laws::REGULATOR[law][0])
      letters = FDB::Replies.our_letters(state, request)
      ours.each do |name, letter|
        quoted = letter.split("\n", -1).flat_map { |paragraph| wrap(paragraph, 60).then { |lines| lines.empty? ? [''] : lines } }
        quotes = {
          'marked' => 'On Mon, 30 Nov 2026 at 09:00, ' + profile['name'] + ' <' + profile['email'] + "> wrote:\n" + quoted.map { |line| '> ' + line }.join("\n"),
          'flattened' => 'On Mon, 30 Nov 9:00 AM , ' + profile['name'] + ' <' + profile['email'] + '> wrote: ' + letter.split.join(' ')
        }
        quotes.each do |style, quote|
          [['Thank you for your request. We are still working on it.', 'received'],
           ['Your information has been deleted from our systems.', 'done'],
           ['To proceed, please send a copy of your passport.', 'wants_id']].each do |theirs, kind|
            reply = theirs + "\n\n" + quote
            expect(classify(FDB::Replies.without_our_words(reply, letters))).to eq(kind), "#{place}, #{name} quoted #{style}: #{theirs}"
          end
          expect(classify(FDB::Replies.without_our_words(quote, letters))).to eq('unclear'), "#{place}, #{name}: our letter alone says nothing about the broker"
          below = quote + "\n\nWe were unable to locate any records matching the information provided."
          expect(classify(FDB::Replies.without_our_words(below, letters))).to eq('no_record'), "#{place}, #{name}: an answer under the quote is read too"
        end
      end
    end
    # A real ticket closure that quoted the whole letter after "wrote:" was read as a refusal, because the letter
    # asks for "the specific reason any part of this request is declined". The reference in the quote still finds it.
    state['requests'].clear
    request = sent_request('us_other')
    closing = 'Dear Requestor, Thank you for submitting a deletion request. We have submitted your information into the ' \
              'platform our organization uses to process data deletion requests. Once the deletion request is complete, you ' \
              'will receive an automated notification. We are closing this ticket at this time but if you have any additional ' \
              "questions or concerns, please do not hesitate to contact us. Kind regards, Privacy Team\n" \
              'On Thu, 26 Nov 3:41 PM , Avery <avery@example.com> wrote: ' + request['body'].split.join(' ')
    expect(classify(closing)).to eq('refused'), 'read whole, the quote is what decides'
    result = read('', 'Subject: Re: Request Updated - ' + request['subject'] + "\n\n" + closing)
    expect([result['ref'], result['kind'], result['answer']]).to eq([request['ref'], 'received', nil])
    expect(request['state']).to eq('acknowledged')
  end

  it 'explains a link to click, and never follows or answers it' do
    request = sent_request
    result = read(request['ref'], 'Please click the link below to verify your email address.')
    expect(result['kind']).to eq('click_link')
    expect(result['answer']).to be_nil
    expect(result['meaning']).to include('never clicks links')
    expect(state['requests'][request['ref']]['state']).to eq('sent'), 'the request stays open'
    expired = read(request['ref'], 'Your verification link has expired.')
    expect(expired['meaning']).to include('formproblem ' + request['ref'] + ' broken')
    expect(expired['meaning']).not_to include('click it yourself')
    expect(FDB::Records.unsent(state)).to be_empty
  end

  it 'changes nothing on a second "use our form" reply after the form went in' do
    request = sent_request('california')
    ref = request['ref']
    state['brokers'][request['broker']]['rights_url'] = 'https://broker.example/privacy-request'
    portal = 'Please submit your request through our privacy portal.'
    expect(read(ref, portal)['kind']).to eq('use_form')
    expect(request['state']).to eq('form')
    FDB::Tracker.mark_sent(state, [ref])
    expect(request['state']).to eq('sent')
    due = request['due_at']
    again = read(ref, portal)
    expect(again['kind']).to eq('use_form')
    expect(again['meaning']).to include('already submitted')
    expect([request['state'], request['due_at']]).to eq(['sent', due]), 'it stays off the forms page and the clock keeps running'
  end

  it 'keeps the alias domain on a moved reply, clears via form, and queues no mail for a form-only answer' do
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Sampleville', 'CA', 'USA', 'california', '', false, 'optout.example.net')
    state['brokers']['b-1'] = { 'name' => 'Form Then Move LLC', 'email' => 'old@move.example.com', 'website' => 'https://move.example.com' }
    request = FDB::Tracker.prepare(state, 1)[0]
    FDB::Tracker.mark_sent(state, [request['ref']])
    read(request['ref'], 'Please submit your request through our privacy portal.')
    expect(request['state']).to eq('form')
    expect(request['via']).to eq('form')
    moved = read(request['ref'], 'This inbox is no longer monitored. Please send your request to dpo@move.example.com instead.')
    expect(moved['kind']).to eq('moved')
    expect(request).not_to have_key('via')
    expect(request['state']).to eq('draft')
    expect(request['body']).to include('1798.105')
    expect(File.read(request['draft'], encoding: 'UTF-8')).to include('From: form-then-move@optout.example.net')
    expect(FDB::Records.unsent(state).map { |item| item['ref'] }).to include(request['ref'])

    # Form-only broker with empty email: answering a refusal does not queue an empty-To email.
    state['brokers']['form-only'] = { 'name' => 'Form Only Broker', 'email' => '', 'website' => 'https://formonly.example.com' }
    sheet = FDB::Tracker.prepare_forms(state, 1, 'form only')[0]
    FDB::Tracker.mark_sent(state, [sheet['ref']])
    refused = read(sheet['ref'], 'Please send a copy of your passport.')
    expect(refused['kind']).to eq('wants_id')
    expect(refused['answer']['to']).to eq('')
    expect(refused['answer']['draft']).to eq('')
    expect(state.fetch('mail', [])).to eq([])
    expect(FDB::Records.unsent(state).map { |item| item['ref'] }).not_to include(sheet['ref'])
    # Second refusal sets notice_due so chase waits 7 days before complaining.
    second = read(sheet['ref'], 'We still require your photo ID.')
    expect(second['answer']['kind']).to eq('final_notice')
    expect(second['answer']['to']).to eq('')
    expect(second['answer']['draft']).to eq('')
    expect(state.fetch('mail', [])).to eq([])
    expect(sheet).to have_key('notice_due')
    expect(FDB::Tracker.chase(state)['complaints']).to eq([]), 'final notice still has its 7 days'
    sheet['notice_due'] = FDB::Clock.now - 1
    expect(FDB::Tracker.chase(state)['complaints'].map { |c| c['ref'] }).to eq([sheet['ref']])
  end
end
