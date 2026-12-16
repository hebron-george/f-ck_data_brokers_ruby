# frozen_string_literal: true

require 'json'
require_relative 'addresses'
require_relative 'clock'
require_relative 'errors'
require_relative 'formcheck'
require_relative 'laws'
require_relative 'outbound'
require_relative 'person'
require_relative 'records'
require_relative 'registry'
require_relative 'storage'
require_relative 'templates'
require_relative 'util'

module FuckDataBrokers
  # Reading what a broker wrote back: what the excuse means, and what to answer.
  #
  # The patterns below are Python regular expressions as the original tool wrote them, kept as strings so they can be
  # joined; Replies.rx compiles each with (?u), so \w, \d and \s take every script as Python's do.
  module Replies
    # A listing can disappear while the broker still keeps the data (issue 157).
    SUPPRESSION = ('\\b(?:your (?:personal )?(?:data|information|listing|record|profile) (?:has been|was|is now) blocked from (?:future |further )?sharing' \
                   '|(?:has|have) (?:now |since |already )?been (?:successfully )?(?:suppressed|opted[- ]out)' \
                   '|(?:was|were|is now|are now) (?:suppressed|opted[- ]out)' \
                   '|we(?: have|[\'’]ve)? (?:now |already )?(?:suppressed|opted you out)' \
                   '|(?:opt[- ]?out|do[- ]not[- ](?:sell|share)) request (?:has been|was) (?:processed|completed)' \
                   '|we (?:have )?(?:processed|completed) your do[- ]not[- ](?:sell|share) request' \
                   '|request types? (?:that )?we (?:have )?(?:processed|completed|fulfilled): (?:1[.)] )?do not (?:sell|share) my personal information(?= *(?:[.!;]|\\Z))' \
                   '|successfully opted[- ]out|(?:\\A|(?<=[.!;] ))(?:your )?opt[- ]?out (?:is |was )?(?:successful|completed?|success)(?=[.!;]|\\Z))\\b')

    # What a broker's reply usually means. Checked in this order; the first match wins.
    REPLY_RULES = [
        ['bounced', '\\b(?:undeliverable|delivery (?:status notification|has failed|failed|incomplete)|could ?n[o\\\']t be delivered|undelivered mail returned|failed permanently|host or domain name not found|address (?:not found|couldn\\\'?t be found)|mailbox (?:unavailable|not found|is full)|user unknown|no such (?:user|recipient|address)|recipient address rejected|mailer-daemon)\\b'],
        ['done', '\\b(?:has|have) (?:now |since |already )?been (?:deleted|removed|erased|processed|completed)\\b|\\b(?:we have|we\\\'ve) (?:now |since |already )?(?:deleted|removed|erased|completed|processed)\\b|\\bwe (?:deleted|removed|erased)\\b|\\b(?:was|were) (?:deleted|removed|erased)\\b|\\bsuccessfully (?:deleted|removed|processed)\\b|\\brequest (?:is|has been) complete'],
        ['use_form', '\\bto submit (?:a |your )?(?:data )?(?:deletion|privacy|removal) request,? (?:please )?click (?:on )?the following link\\b'],
        ['click_link', '\\b(?:click|follow|open|use) (?:on )?(?:the|this) (?:following )?(?:link|button)\\b|\\bverification (?:link|code)\\b|\\b(?:verify|confirm) your e-?mail\\b|\\b(?:verify|confirm)\\b[^.!?]{0,60}\\b(?:link|button)\\b'],
        ['wants_id', '\\b(?:government[- ]issued|photo id|driver\\\'?s licen[cs]e|passport|identity document|proof of identity|copy of (?:your )?id|notari[sz]ed|power of attorney)\\b'],
        ['wants_details', '\\b(?:(?:would you mind|could you|please|kindly)(?: please)? (?:provid(?:e|ing)(?: us with)?|send(?:ing)?(?: us)?|confirm(?:ing)?) (?:the |your )?|we (?:will )?(?:need|require) your )[^.!?;]{0,70}\\b(?:post ?code|postal address)\\b'],
        ['wants_details', '\\b(?:additional|more|further) (?:information|details|identifiers)\\b|\\b(?:insufficient|not (?:have )?(?:sufficient|enough)|(?:do|does) not have (?:sufficient|enough)) information\\b|\\bplease (?:provide|reply with|send)\\b[^.!?]{0,80}\\b(?:date of birth|address|phone|full name)\\b' \
                          '|\\bwe(?: will|[\\\'’]ll)? (?:need|require) (?:your|the|you to provide)\\b[^.!?]{0,40}?\\b(?:date of birth|address|phone|full name)\\b'],
        # A scoped search or one still in progress cannot settle the whole request.
        ['no_record', '\\b(?:we )?do not hold (?:you|your personal data) on our database(?= *(?:[.!?;]|\\Z))' \
                      '|\\b(?:do|does) not (?:have|hold) any (?:matching (?:records?|data|information)|personal (?:records?|data|information) (?:about|on|for|relating to) you)(?= *(?:[.!?;]|\\Z))' \
                      '|\\b(?:am|was|been) unable to (?:locate|find) any (?:matching )?(?:personal )?(?:records?|data|information)\\b(?: to erase| (?:matching|relating to) (?:your details|the details provided))?(?= *(?:[.!?;]|\\Z))' \
                      '|\\bno evidence of (?:pii|personal data) (?:data )?processing based on the information supplied\\b'],
        ['done', '\\b(?:this|your request) (?:was|has been) actioned(?: on \\d[\\d/.-]*)?(?= *(?:[.!?;]|\\Z))'],
        # Nothing held is about you, not about your request: "no record of the consumer request you sent", "no information
        # about your request yet" and "did not identify any records yet" leave the request open.
        # The search is theirs: "your email did not identify any personal data we could match" is a refusal.
        # Only your address, name or data "does not exist": a reference number or a mailbox that does not exist says nothing
        # about what they hold. "We don't see any account" is left out: a listing needs no account, and "no account, so we
        # cannot verify you" is a refusal. "If you don't see any records about you" asks you to look; it says nothing is held.
        ['no_record', '\\b(?:found no|did not (?:locate|find)|(?:were|are) unable to (?:locate|find)|could not (?:find|locate)|no records? (?:matching|found|were found|was found))\\b[^.!?]{0,120}\\b(?:records?|information|data|match)|\\b(?:have|has|hold|holds) no (?:personal )?(?:records?|data|information)\\b|\\b(?:provided|returned|produced) no (?:results|matches)\\b|\\bnot (?:found|located) (?:in|on|within) our (?:systems?|records|databases?|files|platforms?|(?:web)?sites?|services?)\\b|\\bnothing (?:matched|was found)\\b|\\b(?:(?:do|does) not|don[\\\'’]?t|doesn[\\\'’]?t) (?:have|hold) (?:any )?(?:of your )?(?:records?|data|(?:personal )?information)\\b[^.!?]{0,60}\\b(?:about|on|for|matching|associated)\\b(?!\\s+(?:your|the|this|that) (?:request|enquiry|inquiry|ticket)\\b)(?![^.!?]*\\byet\\b)' \
                      '|\\b(?:do|does) not (?:have|hold) (?:a|any) record of (?:the |this )?(?:consumer|individual|person|data subject)\\b(?![\\\'’]|\\s+requests?\\b)' \
                      '|\\b(?:we|i|our [\\w-]+) did not identify any (?:personal )?(?:data|information|records?)\\b(?!\\s+yet\\b)' \
                      '|\\b(?:do|does|did) not contain (?:any )?(?:personal )?(?:data|information|records?) (?:attached to|matching|associated with|linked to|connected to)\\b' \
                      '|\\b(?:e-?mail(?: address)?|address|name|data|information|details|records?|profile)\\b[^.!?]{0,60}?\\b(?:does|do) not exist in our (?:systems?|records|databases?|files)\\b' \
                      '|(?<!\\bif you )(?<!\\bif we )\\b(?:do not|don[\\\'’]?t|did not|didn[\\\'’]?t) (?:see|find|locate) any (?:records?|data|information|profiles?)\\b'],
        ['moved', '\\b(?:instead|no longer (?:monitored|used|in use|active)|not monitored|new (?:e-?mail )?address|(?:send|direct|forward|submit|resubmit) (?:your|this|the|all|any|such)\\b[^.!?]{0,60}\\bto)\\b[^!?]{0,260}?[\\w.+-]+@[\\w-]+\\.\\w'],
        # "Complete the Data Subject Rights Request Form here" opens a sentence or a step and tells you to; "we will complete the
        # removal from our portal" is a receipt, so words between "complete the" and "form" count only at the start.
        ['use_form', '\\b(?:web ?form|online form|our form|privacy (?:portal|center|request page)|opt[- ]?out (?:form|page|portal)|submit (?:your|the|a) request (?:through|via|using|at|on)|complete (?:the|our) (?:form|portal)|(?:\\A|(?<=[.!?:;)] ))complete (?:the|our) (?:[\\w-]+ ){1,5}?(?:form|portal)|(?:do|does) not (?:accept|process)[^.!?]{0,60}(?:by|via|through|over) e-?mail|(?:sent|submitted|received) (?:by|via|through) e-?mail (?:are|is) not (?:processed|accepted)|not intended for privacy[- ]related requests|not monitored)\\b|\\b(?:this|the|our) (?:e-?mail address|address|inbox|mailbox)\\b[^.!?]{0,40}\\b(?:does not|cannot|will not) (?:accept|process|take)\\b|\\b(?:please|you (?:must|need to|will need to|have to))\\b[^.!?]{0,80}\\b(?:use|complete|submit|fill (?:in|out))\\b[^.!?]{0,60}\\b(?<!contact )(?:form|portal|privacy (?:choices|cent(?:er|re)))\\b|\\b(?:to|can|may) (?:opt[- ]?out|submit (?:a|your) request|exercise your (?:privacy )?rights)\\b[^.!?]{0,80}\\b(?:visit|go to|use|using)\\b|\\bplease visit\\b[^.!?]{0,80}\\b(?:opt[- ]?out|privacy|request)'],
        ['refused', '\\b(?:unable to (?:process|verify|honou?r|complete|fulfil)|cannot (?:process|verify|honou?r|complete|fulfil)|can\\\'?t (?:process|verify)|(?:is|has been|are) (?:denied|declined|rejected)|we (?:deny|decline)|not (?:subject to|covered by|applicable)|does not apply|exempt|(?:only|solely) (?:to|for) residents|will not be (?:taking action|acting) on)\\b|\\b(?:have|has) not (?:been )?(?:deleted|removed|erased|processed)\\b|\\bcannot be (?:deleted|removed|erased|processed|completed|honou?red)\\b'],
        ['suppressed', SUPPRESSION],
        ['received', '\\b(?:received|receipt of|acknowledge|thank you for (?:contacting|your)|ticket|case (?:number|id)|(?:will|\\\'ll) (?:respond|review|process|get back|delete|remove|erase)|will be (?:deleted|removed|erased|suppressed|processed|completed)|(?:aim|try|strive) to (?:respond|reply|get back)|request has been (?:successfully )?(?:submitted|logged|created))\\b' \
                     '|\\b(?:not (?:been )?(?:completed|processed|finished) yet|(?:stays?|remains?) open|on file|in progress|pending|under review|being (?:processed|reviewed)|will (?:email|contact|notify|update|reach out to) you|will be in touch)\\b'],
        # Checked last, so each reads only a reply nothing above could: a receipt, a demand or a refusal beside it still wins.
        # Issue 136: a list of the request types they processed that names the deletion. A list naming only "do not sell" is
        # set aside for "done" (SALE_ONLY), so it does not reach this.
        ['done', '\\brequest types? (?:that )?(?:we|you) (?:have )?(?:processed|completed|fulfilled)\\b[^!?;]{0,200}?\\b(?:delete|deletion|erase|erasure)\\b'],
        # Issue 137: "we have not found any records" and "we were not able to locate any information" say nothing is held, as
        # "we did not find" does; so does "we did not identify any personal data" (issue 138), read here and not as a taught
        # phrase, which is checked first and would close a reply that refuses or asks for details beside it. What was looked for must follow the verb ("we have not found your request" is about the
        # letter), and a sentence that says the search goes on ("yet", "so far", "the search continues") closes nothing. The
        # look ahead stops after 200 characters, so a long reply with no full stops costs no more than it did.
        ['no_record', '\\b(?:(?:have|has) not (?:found|located|identified|been able to (?:find|locate|identify))|(?:were|was|are|is) not able to (?:find|locate|identify)|(?:did|could) not identify)' \
                      ' (?:any |a |your )?(?:personal |matching )?(?:records?|information|data|details|match(?:es)?|profiles?|listings?|entries)\\b' \
                      '(?![^.!?;]{0,200}\\b(?:yet|so far|still|continu\\w*|ongoing|further|more time|remain\\w*|at this (?:stage|time|point))\\b)'],
    ]

    MEANING = {
        'suppressed' => 'They report a successful opt-out or suppression. They may still hold your data. Deletion is unconfirmed.',
        'done' => 'They say it is done. A broker saying so is a claim, not proof, but it is the answer you wanted.',
        'no_record' => 'They say they hold nothing on you. Fine. One down.',
        'click_link' => 'They want you to click a link to confirm. This tool never clicks links for you. Look at where the link goes: if it is on the broker\'s own website, click it yourself. If it goes anywhere else, ignore it. Decide soon: these links expire, some within the hour, and a request nobody confirms is usually cancelled.',
        'wants_id' => 'They want your ID. A company that sells personal data wants more personal data. No.',
        'use_form' => 'They want you to use their web form. You already asked in writing; they just prefer a form with a CAPTCHA.',
        'wants_details' => 'They want more details about you before they will delete the details they have about you.',
        'refused' => 'They refused. Answer once; if they refuse again, send the final notice.',
        'received' => 'An automatic "we got it". Means nothing yet. The clock keeps running.',
        'bounced' => 'Your letter bounced: that address is dead and nothing reached them. Look on their own website for a privacy address or a form.',
        'moved' => 'They want the request sent to a different address. I only believe an address on the broker\'s own domain; check any other one on their website before you use it.',
        'unclear' => 'I cannot tell what this means. Read it yourself; if they ask for a link click or an ID, do not.',
    }


    # Words that mention something without saying it happened or is wanted. Each runs to the next comma or the end of the
    # sentence, and is removed before the rules named for it are checked.
    # "You do not need to fill in the opt-out form" is not a demand to use the form (checked for every rule).
    NOT_NEEDED = '\\b(?:(?:do|does|did) not|don\\\'?t|doesn\\\'?t|no) need to\\b[^.!?;]*'
    # "We have not asked for any additional information" and "we do not require government identification" deny a demand;
    # read as the demand, they got an answer about an ID or details nobody asked for. Set aside to the next comma or "but",
    # so "we do not require ID, but please send your date of birth" is still a demand for details.
    # "Your message states that we required an identity document" quotes our letter back to deny it
    NOT_ASKED = ('\\b(?:(?:do|does|did|have|has|had) not|don[\\\'’]?t|doesn[\\\'’]?t|didn[\\\'’]?t|haven[\\\'’]?t|hasn[\\\'’]?t|never)' \
                 ' (?:ask(?:ed)?|request(?:ed)?|require[ds]?|need(?:ed)?|demand(?:ed)?)\\b(?:(?!\\bbut\\b| - |[–—])[^.!?;,:])*' \
                 '|\\b(?:states?|claims?|says|said|suggests?) that (?:we|[\\w.\\\'’ -]{1,40}) (?:required|asked|demanded|requested)\\b(?:(?! - |[–—])[^.!?;,:])*')
    # A colon or a dash ends the denial as a comma does: "we do not require a notarized letter - please send a copy of your ID"
    # still asks for the ID.
    # "We will write once all actions have been completed" is not done; "after review, it has been deleted" still is.
    NOT_YET = '\\b(?:once|when|after|until|as soon as|if)\\b[^,.!?;]*'
    # "We will be in touch if we need any additional information" is not a request for more details,
    # and nor is "if you require further details ... please visit our privacy policy": that offers details and points to a page.
    # "If you have any additional information to add, feel free to reply" invites more; it does not demand it.
    # "If additional information is needed, we will contact you" says it in the passive (issue 97).
    # Look ahead to the policy link. Only set aside the offer itself, so a request for details before the link still counts.
    IF_WE_NEED = +'\\bif (?:[^,.!?;]{0,60}?\\bor )?(?:we|they|our team) (?:reasonably )?(?:need|require)s?\\b[^,.!?;]*|\\bif (?:any )?(?:additional|more|further|other) (?:information|details|identifiers) (?:is|are) (?:needed|required|necessary)\\b[^,.!?;]*|\\bif you have (?:any )?(?:additional|more|further|other) (?:information|details|context)\\b[^.!?;]{0,300}?\\b(?:feel free|you (?:may|can)|(?:are|be) welcome)\\b[^.!?;]*|\\b(?:if you (?:need|require|want|would like|wish to (?:have|receive|obtain|know))|for) (?:any )?(?:additional|more|further) (?:information|details)\\b(?=[^.!?;]{0,500}?\\b(?:see|visit|refer|consult|click|go to|please (?:review|view|read))\\b)'
    # ("Please review our policy" points to a page; "please provide your address so we can review your request" does not.)
    # ... and the same pointer the other way round: "please see our privacy policy for more information". Only where it ends
    # the sentence: "please see the attached form for further details and reply with your date of birth" still asks.
    IF_WE_NEED << ('|\\b(?:see|visit|refer to|consult|review|view|read) (?:our|the)\\b[^.!?;]{0,80}?\\bfor (?:any )?(?:additional|more|further) ' \
                   '(?:information|details)\\b(?: (?:about|on|regarding|concerning)\\b[^,.!?;:]*)?(?= *(?:[.!?;]|\\Z))')
    # "We have processed your request and were unable to find any data" is not a deletion: nothing was held.
    NOTHING_FOUND = '\\b(?:processed|completed?)\\b(?:(?!delet|remov|eras|suppress)[^!?]){0,80}?\\b(?:(?:unable to|did not|could not|cannot) (?:find|locate)|found no)\\b'
    # "It has not been processed yet" and "we need an additional 45 days" are not refusals: a sentence that says the
    # request is still open is set aside, and so is "if we are unable to verify it, we will write".
    STILL_OPEN_WORDS = '\\b(?:yet|pending|in progress|under review|being (?:processed|reviewed)|additional (?:time|\\d+ (?:calendar |business )?days))\\b'
    STILL_OPEN = '[^.!?;]*' + STILL_OPEN_WORDS + '[^.!?;]*'
    # "Your request has been processed and your record will be removed within 30 days" is a promise, not a deletion:
    # nothing is gone yet, so the request stays open and is chased like any other.
    PROMISED = '\\b(?:processed|completed?|actioned)\\b(?:(?!delet|remov|eras|suppress)[^!?]){0,120}?\\b(?:if (?:present|found|it exists)|will be (?:deleted|removed|erased|suppressed)|(?:will|[\\\'’]ll|shall) (?:delete|remove|erase|suppress)|within \\d+ (?:business |calendar |working )?days)\\b'
    # Issue 111: a deletion they cannot vouch for, that only may have happened, or that depends on whether they held anything
    # says nothing happened. "We cannot confirm that your data has been deleted", "it may have been removed" and "if we hold
    # any records, they have been deleted" are set aside to the end of their sentence; "we can confirm it has been deleted" stays.
    # An auto-responder that "does not constitute confirmation that your request has been processed" says it has
    # not been (issue 138).
    NOT_SAID = ('\\b(?:cannot|can ?not|can[\\\'’]?t|could ?n[o\\\'’]?t|unable to|not able to)\\b (?:confirm|verify|guarantee|say|tell|state|determine)\\b[^.!?;]*' \
                '|\\b(?:may|might|could|should) (?:already |now )?have been\\b[^.!?;]*' \
                '|\\bif (?:any|there (?:is|are|was|were)|you (?:were|are|appear\\w*) (?:in|on|listed)|(?:we|they|it|our (?:company|systems?|records|databases?)) (?:holds?|held|have|has|had|maintain\\w*|stores?|stored|possess\\w*|keeps?|kept|retain\\w*|finds?|found|locate[sd]?))\\b[^.!?;]*' \
                '|\\b(?:does|do|did|is|are) not (?:constitute|represent|amount to|serve as|mean|indicate|imply|confirm)\\b[^.!?;]*' \
                '|\\b(?:is|are) not (?:a|an|your) (?:confirmation|notice|notification)\\b[^.!?;]*')
    # Issue 136: the letter asks for deletion and for an end to the sale of your data. "Your Do Not Sell request has been
    # processed" confirms only the second, so a sentence that names a sale opt-out and no deletion is set aside for "done".
    # A list of processed request types is one sentence: "1." numbers an item and ends nothing.
    SALE_ONLY = '\\b(?:do[- ]not[- ](?:sell|share)|opt(?:ed)?[- ]?out of (?:the )?(?:sale|sharing))\\b'
    DELETION_WORDS = '\\b(?:delet|eras|remov)'
    LIST_SENTENCE = '(?<!\\d)[.!?;]'
    # "No data was deleted", "it has not been removed": said anywhere in the reply, the deletion did not happen, whatever else it
    # says was "processed". Checked over the whole reply, unlike what is set aside, which takes words out of one sentence.
    DENIED = ('\\b(?:have|has|had|was|were|is|are) not (?:yet )?(?:been )?(?:deleted|removed|erased|suppressed)\\b' \
              '|\\b(?:no|none of (?:your|the|our)) (?:personal )?(?:data|information|records?|details)\\b[^.!?;]{0,30}?\\b(?:was|were|has been|have been|is being|will be) (?:deleted|removed|erased|suppressed)\\b' \
              '|\\bnothing (?:was|has been|will be) (?:deleted|removed|erased|suppressed)\\b')
    # "We cannot confirm whether we hold information under another email": a search they say may have missed you closes nothing.
    HEDGED = '\\b(?:cannot|can ?not|can[\\\'’]?t|could ?n[o\\\'’]?t|unable to|not able to)\\b (?:confirm|say|tell|determine|rule out|guarantee)\\b (?:whether|if)\\b'
    # "We have no record of receiving your request" is about the letter, not the person; "if no records are found, there is
    # nothing to delete" says what would happen. Neither says they hold nothing on you.
    NO_RECORD_OF_US = +'\\bno (?:records?|trace) of (?:(?:your|the|a|an|any|this|our) )?(?:receiv|request|e-?mail|letter|message|correspondence|previous|prior|earlier)\\w*\\b[^.!?;]*|\\bif\\b[^,.!?;]*'
    # "We did not find your request in our records" is about the letter too (issue 137).
    NO_RECORD_OF_US << '|\\b(?:did|do|have|has|could) not (?:find|found|locate|located) (?:your|the|this|that|our|a|an|any) (?:request|e-?mail|letter|message|correspondence|ticket|submission)\\w*\\b[^.!?;,]*'
    # "Your data has been deleted. For any future request, please use our online form" says how to ask next time; the
    # deletion is the answer (PR 105).
    NEXT_TIME = +'\\b(?:for|in|with) (?:any |all )?(?:future|further|other|new|subsequent|additional) (?:requests?|enquir\\w*|inquir\\w*|questions?|privacy matters)\\b[^.!?;]*'
    # "We will send you an email confirming that your record has been opted out" tells what a later email will say (issue 97).
    # Set aside from the promise to the end of its sentence; "we can confirm it has been deleted" and "it has been deleted,
    # and you will receive a confirmation" still say it happened.
    WILL_TELL = '\\b(?:will|[\\\'’]ll|shall) (?:send|e-?mail|notify|write|confirm|let you know|receive)\\b[^.!?;]*'
    # An out-of-office note says "unable to respond" or "cannot process email" about the sender's week, not about the request.
    AUTOMATIC = '(?:(?:re|fwd?|aw|tr) ?: ?)*(?:auto(?:matic)?[- ]?(?:reply|response)|out of (?:the )?office) ?:'
    # Separate thanks and optional offers from a new request for a postal identifier.
    IF_WE_NEED << ('|\\bthank(?:s| you) for (?:[\\w-]+ ){0,4}?(?:additional|more|further) (?:information|details)\\b' \
                   '|\\bif you (?:would like us to investigate (?:this matter )?further|believe (?:that )?we hold other information),? please (?:could|can) you provide (?:some )?(?:additional|further) information\\b' \
                   '|\\bif you have not already done so, please provide [^.!?;]{1,90} as this may help us\\b')
    NEXT_TIME << '|\\bif you have (?:more than one|another|additional) e-?mail address\\b[^.!?;]{0,200}?\\b(?:web ?form|online form)\\b'
    SET_ASIDE = {'done' => NOT_SAID + '|' + NOT_YET + '|' + NOTHING_FOUND + '|' + PROMISED + '|' + WILL_TELL, 'wants_details' => IF_WE_NEED, 'refused' => NOT_YET + '|' + STILL_OPEN,
                 'no_record' => NO_RECORD_OF_US, 'use_form' => NEXT_TIME}
    SET_ASIDE['suppressed'] = SET_ASIDE['done'] + '|\\bwhether\\b[^.!?;]*'
    # What rules a reading out wherever it is said in the reply. Both close a request, and a wrong close costs far more than a
    # reply left for you to read, so either one gives way to a denial or a hedge anywhere in it.
    NOT_IF = {'done' => DENIED + '|' + HEDGED, 'no_record' => HEDGED,
              'suppressed' => DENIED + '|' + HEDGED + '|' + STILL_OPEN_WORDS +
                              '|\\b(?:unsuccessful|failed|not (?:yet )?(?:been )?(?:blocked|opted out|successful))\\b' +
                              '|' + SUPPRESSION + '(?: of [^.!?;]{0,120}?)? *(?:\\?|(?:only )?(?:if|once|when|after|unless)\\b)'}
    # "Please reply within 15 days. If you do not, we will be unable to complete the request" warns of a refusal that has not
    # happened. NOT_YET stops at the comma, so the warning after it is set aside too, to the end of its sentence.
    # Only a missing answer from you or to them: "if you do not reside in California, we cannot" is a refusal and stays.
    # "Without your reply" warns only where it opens the sentence: "it was closed without a response and cannot be completed"
    # says it has already happened, and that is a refusal.
    IF_NO_ANSWER = '(?:' + ('\\bif (?:you|we) (?:do not|don\\\'?t|does not|doesn\\\'?t|did not|didn\\\'?t)(?:,| (?:reply|respond|verify|confirm|answer|complete|provide|hear|receive)\\w*\\b)' \
                    '|\\bif we (?:receive|hear) no\\b|(?:\\A|(?<=[.!?;:])) *without (?:a|your) (?:reply|response)\\b') + ')[^.!?;]{0,200}'
    # The local part of a mailbox meant for privacy requests, when a reply lists one per team.
    PRIVACY_INBOX = '(?:privacy|dpo|gdpr|ccpa|dsar|dsr|data[._-]?(?:protection|privacy|requests?)|opt-?out|removals?)[\\w.+-]*@'


    # Compiled patterns, made once each.
    COMPILED = {}
    def self.rx(pattern, options = 0)
      COMPILED[[pattern, options]] ||= Util.re(pattern, options)
    end

    def self.set_aside(kind, flat)
      # The reply without the words set aside for a rule. For "refused" it gives exactly what
      # flat.gsub(SET_ASIDE['refused'], ' ') gives, in time that grows with the length of the reply and not with its
      # square: that pattern looks ahead to the end of the sentence from every letter, so a long reply with no full stops
      # (a table, a footer, a pasted log) held up everything behind it. Here each sentence is asked once where its last
      # still-open word is; before that word the pattern always matches where it stands, and after it only a "once ..."
      # clause can. A warning about a missing answer (IF_NO_ANSWER) is taken out first; it starts at a fixed phrase and
      # stops within its sentence, so it adds no square time.
      if kind == 'done' # a sale opt-out alone leaves the deletion open (issue 136)
        flat = flat.split(rx('(' + LIST_SENTENCE + ')'), -1).reject { |piece| piece.match?(rx(SALE_ONLY)) && !piece.match?(rx(DELETION_WORDS)) }.join
        return '' if flat.match?(rx(SUPPRESSION)) && !flat.match?(rx('\b(?:deleted|removed|erased)\b')) # "request completed" alongside a suppression is still only a suppression
      end
      return flat.gsub(rx(SET_ASIDE[kind]), ' ') unless kind == 'refused'

      flat = flat.gsub(rx(IF_NO_ANSWER), ' ')
      either, not_yet, out = rx(SET_ASIDE['refused']), rx(NOT_YET), []
      flat.split(/([.!?;])/, -1).each do |piece|
        last, at = -1, 0
        piece.to_enum(:scan, rx(STILL_OPEN_WORDS)).each { last = [last, Regexp.last_match.begin(0)].max }
        loop do
          found = piece.match(at <= last ? either : not_yet, at)
          break unless found

          out << piece[at...found.begin(0)] << ' '
          at = found.end(0)
        end
        out << piece[at..].to_s
      end
      out.join
    end

    # The tool rewrites its own rules. A reply it cannot read costs you one line: a few words from it and what they meant.
    # From then on it reads that reply by itself. learned.json holds the rules people sent in, so everyone's copy gets smarter.
    # Replies that still want something from the person, or say the letter did not arrive: a taught rule never closes one.
    HOLDS_OPEN = %w[bounced click_link wants_id wants_details moved use_form refused].freeze
    # Words found in nearly every reply, receipts and refusals alike. A rule that closes a request needs at least one other word.
    EVERYDAY_WORDS = %w[a an the and or but of to in on at for from by with as is are was were be been being has have had do does did will would can could
                        shall should may might must this that these those it its we us our ours you your yours i me my they them their he she his her
                        not no yes please thank thanks kindly regards dear hello hi team support privacy customer service department
                        request requests requested email e-mail mail message letter inquiry enquiry ticket case reference response reply
                        data information personal details record records account file your's received receive receipt contact contacted contacting
                        about regarding concerning further additional any all some more other time now today soon here there so if when which
                        who what process processed processing review reviewed handle handled].freeze
    LEARNED = Storage::DATA.join('learned.json').exist? ? JSON.parse(File.read(Storage::DATA.join('learned.json'), encoding: 'UTF-8')) : []
    SETTLED = { 'done' => 'it is deleted', 'no_record' => 'they hold nothing on you' }.freeze # what closes a request for good

    def self.teach(state, kind, phrase)
      phrase = Util.squash(phrase.to_s.downcase)
      if !MEANING.key?(kind) || kind == 'unclear'
        raise Errors::Oops, 'What it meant must be one of: ' + MEANING.keys.reject { |k| k == 'unclear' }.join(', ') + '.'
      end
      count = Util.words(phrase).size
      raise Errors::Oops, 'Give 2 to 12 words from the reply; that was ' + count.to_s + '. A short piece that carries the meaning is enough.' unless (2..12).cover?(count)
      raise Errors::Oops, 'Leave out numbers, addresses and links: a rule is meant to be shared, so it carries nothing about anyone.' if phrase.match?(rx('[\d@/]'))

      if (SETTLED.key?(kind) || kind == 'suppressed') && (phrase.scan(rx("[\\w'’]+")) - EVERYDAY_WORDS).empty?
        # "your request" taught as done would close every request whose next reply says "we received your request".
        raise Errors::Oops, '"' + phrase + '" is in almost every reply, so as a rule that closes a request it would close requests that are still open. ' \
                            'Give the words that say it is ' + { 'done' => 'deleted', 'suppressed' => 'suppressed', 'no_record' => 'not held' }[kind] + '.'
      end
      state['learned'] = (state['learned'] || []).reject { |rule| rule[1] == phrase } + [[kind, phrase]]
      { 'rules_you_taught' => state['learned'].size, 'share' => share(state) }
    end

    # What you taught it, with nothing about you in it; post it as an issue and every copy learns it.
    def self.share(state)
      (state['learned'] || []).map { |kind, phrase| kind + ': ' + phrase }
    end

    # What is read of one reply from a mailbox or a paste. A broker's answer is a page or two; a rule that looks ahead through
    # a sentence costs more the longer the reply, so one made very long on purpose could hold a run, and every run behind it.
    READ_LIMIT = 100_000

    def self.classify(text, learned = [])
      flat = Util.squash(text.to_s.downcase).gsub(rx(NOT_NEEDED), ' ').gsub(rx(NOT_ASKED), ' ')
      said = {}
      # The reply as a rule for this meaning reads it, or nil where something in it rules the meaning out.
      words_for = lambda do |kind|
        unless said.key?(kind)
          said[kind] = if NOT_IF.key?(kind) && flat.match?(rx(NOT_IF[kind])) then nil
                       elsif SET_ASIDE.key?(kind) then set_aside(kind, flat)
                       else flat
                       end
        end
        said[kind]
      end
      built_in = lambda do
        REPLY_RULES.each do |kind, pattern|
          words = words_for.call(kind)
          next unless words && words.match?(rx(pattern))

          return kind == 'refused' && flat.match?(rx('\A(?:' + AUTOMATIC + ')')) ? 'received' : kind # an automatic reply refuses nothing
        end
        'unclear'
      end
      # A rule someone taught is checked first, against the same words as the built-in rule for its meaning: a taught
      # "has been deleted" must not bring back what the safeguards above took out (issue 111). A taught rule that closes
      # the request gives way when the built-in rules find a demand, a refusal or a bounce in the same reply: one taught
      # phrase applies to every broker, and a reply that asks for an ID must never close a request because it also
      # carries the taught words.
      (learned.to_a + LEARNED).each do |kind, phrase|
        next unless MEANING.key?(kind) && (words_for.call(kind) || '').include?(phrase)
        return built_in.call if (SETTLED.key?(kind) || kind == 'suppressed') && HOLDS_OPEN.include?(built_in.call)

        return kind
      end
      built_in.call
    end

    # The broker's own number for the request (issue 115): "Ticket #48213", "Case Number: 00123456", "your request ID is
    # DSR-10447", "Your request (12345) has been received", "[#REQ-237981]". Quoting it in a follow-up or a complaint shows the request entered their system. A
    # number has a digit and at least four characters; ours (req-...) and dates are not theirs. Not "confirmation" or
    # "code": those are what a broker sends to verify you, not a number for the request.
    # Each run of spaces is taken by one \s* only: "\s*[:#]?\s*\(?#?\s*" let three of them share one run, so "ticket"
    # followed by a few thousand spaces took minutes, and a reply made that way held up every run behind it. The text it
    # finds is the same: spaces, then a ":" or "#" with spaces after it, then "(" or "#" with spaces after them.
    THEIR_LABEL = '\b(?:ticket|case|request|reference|ref|incident|inquiry|enquiry|submission|dsar|dsr)(?:\s*(?:number|no\.?|num|id))?(?:\s+is)?\s*(?:[:#]\s*)?(?:\(#?\s*|#\s*)?([A-Za-z0-9][\w-]{3,40})'
    THEIR_STAMP = '#([A-Za-z]{2,8}-\d{3,})\b|\b((?:DSAR|DSR|REQ|CASE|TKT|INC)-\d{4,})\b'

    # The first number a broker's reply gives its request, in its own spelling; '' if none. `ours` is the reply as the
    # rules read it, with every sentence of our own letters taken out: a number only in what we wrote is not theirs.
    def self.their_ref(text, ours = '')
      text.to_s.to_enum(:scan, rx(THEIR_LABEL + '|' + THEIR_STAMP, Regexp::IGNORECASE)).each do
        number = Regexp.last_match.captures.find { |part| Util.present?(part) }.sub(/[-_]+\z/, '')
        if number.match?(rx('\d')) && number.length >= 4 && !number.match?(/\Areq-[0-9a-f]{8}\z/i) &&
           !number.match?(rx('\A\d{1,4}[-_]\d{1,2}[-_]\d{1,4}\z')) && (ours.empty? || ours.include?(number.downcase))
          return number
        end
      end
      ''
    end

    # Replies quote the subject line, and the subject line carries the reference.
    def self.find_ref(state, text)
      text.to_s.downcase.scan(/req-[0-9a-f]{8}/).find { |ref| state['requests'].key?(ref) } || ''
    end

    # Requests a reply with no reference could answer (issue 115). Brokers rewrite subject lines, and the reference goes
    # with them; what stays is the broker: its mail domain on a pasted From line or in a signature, or its name in the letter
    # it quotes. A mail provider's domain says nothing, and a name counts only as whole words, without its legal form.
    # Nothing is recorded from this: the person picks. A name is the weaker sign, since footers and dates carry names too
    # ("Follow us on LinkedIn", "Wednesday"), and some brokers are called that.
    def self.maybe_refs(state, text, most = 9)
      flat = Util.squash(text.to_s.downcase)
      # 2 when the reply carries the broker's own mail domain, 1 when only its name, 0 when neither.
      sign = lambda do |broker|
        domain = Addresses.email_domain(broker['email'])
        return 2 if Util.present?(domain) && !Inbound::SHARED_MAIL.include?(domain) && flat.match?(rx('(?<![\w-])' + Regexp.escape(domain) + '(?![\w-])'))

        words = Util.words(Registry.name_key(broker['name'] || ''))
        words.join.length >= 4 && flat.match?(rx('(?<!\w)' + words.map { |word| Regexp.escape(word) }.join('\W+') + '(?!\w)')) ? 1 : 0
      end
      found = state['requests'].values.map { |request| [sign.call(state['brokers'][request['broker']] || {}), request] }.select { |how, _| how.positive? }
      # The person types the first number in a hurry, so the likeliest comes first: the company's own mail domain, then a
      # name alone; a request still open, then a closed one (a broker can confirm a deletion after an earlier receipt);
      # the latest letter, then older ones, then letters never marked sent (issue 96). A name alone still counts when a
      # domain matched too: a broker can answer from a privacy service's domain, not the one the letter went to.
      found = Util.stable_sort(found) { |how, request| [-how, Inbound::CLOSED.include?(request['state']) ? 1 : 0, -(request['sent_at'] || 0)] }
      found.first(most).map { |_, request| request['ref'] }
    end

    # One line that tells requests apart: the reference, the company, when the letter went, where it stands.
    def self.about(state, ref)
      request = state['requests'][ref]
      company = (state['brokers'][request['broker']] || {}).fetch('name', request['broker'])
      went = Util.present?(request['sent_at']) ? 'sent ' + Clock.day(request['sent_at']) : ''
      theirs = Util.present?(request['their_ref']) ? 'their number ' + request['their_ref'] : ''
      [ref, company, went, Tracker.request_states(state)[ref], theirs].select { |part| Util.present?(part) }.join('  ')
    end

    # Replies quote the letter they answer, and our letters name the very outcomes the rules look for: "the specific reason
    # any part of this request is declined", "if you hold no record matching the details", "you have asked for an identity
    # document". Read as the broker's words, a quoted reminder closes a request that is still open and a quoted answer counts
    # as a second refusal. So every sentence the tool writes on a request is taken out of the reply before it is read.
    #
    # Everything this tool writes on a request, in its current words, the way a broker would quote it back.
    def self.our_letters(state, request)
      broker = state['brokers'][request['broker']]
      profile, law, ref = Person.for_broker(state['profile'], broker), request['law'], request['ref']
      letters = [request['subject'], request['body'], Templates.form_text(profile, law, ref), Templates::ID_WALL]
      letters += [nil, true, false].map { |everything| Templates.first_letter(profile, broker, law, ref, everything)[1] }
      if Util.present?(request['sent_at'])
        letters += [Templates.reminder_letter(profile, broker, law, request)[1]] + Templates::ANSWERS.keys.map { |kind| Templates.answer_letter(profile, broker, law, request, kind)[1] }
        letters << Templates.final_notice(profile, broker, law, request)[1] if Util.present?(Laws::REGULATOR[law][0])
        letters << request['partial_body'] if Util.present?(request['partial_body'])
      end
      letters
    end

    # One sentence of ours as a pattern, word for word. Kept, a few hundred at most, as Python's re module keeps them:
    # the same letters are looked for in every reply to a request.
    QUOTES = {}
    def self.quote_pattern(words)
      QUOTES.clear if QUOTES.size >= 512
      QUOTES[words] ||= Util.re('(?<!\w)' + words.map { |word| Regexp.escape(word) }.join('\W+') + '(?!\w)')
    end

    # The reply with our sentences taken out, wherever they are quoted and however they are marked (>) or rewrapped.
    # A sentence is matched word for word, whatever stands between the words: a helpdesk that re-spaces a quote ("above ,
    # say so") or swaps its quote marks still quoted us, and what is left would read as the broker's own words (issue 111).
    def self.without_our_words(text, letters)
      flat = ->(words) { Util.squash(words.to_s.downcase.tr('’', "'")) }
      reply = flat.call(text.to_s.gsub(/^[ \t]*(?:>[ \t]?)+/, ' '))
      letters.each do |letter|
        sentence_words(letter, flat).each do |words|
          next unless reply.include?(words.max_by(&:length)) # a quote has every word; most letters are not the one quoted

          reply = reply.gsub(quote_pattern(words), ' ')
        end
      end
      reply
    end

    # The words of each whole sentence of a letter, made once per letter: the same letters are looked for in every reply.
    SENTENCES = {}
    def self.sentence_words(letter, flat)
      SENTENCES.clear if SENTENCES.size >= 256
      SENTENCES[letter.to_s] ||= begin
        sentences = Util.splitlines(letter.to_s).flat_map { |line| line.split(rx('(?<=[.!?])\s+')) }.map { |part| flat.call(part) }.uniq
        sentences.filter_map do |sentence|
          words = sentence.scan(rx('\w+'))
          words if Util.words(sentence).size >= 3 && words.any? # whole sentences only, never a stray word that could be part of theirs
        end.freeze
      end
    end

    # A confirmation can name one of the addresses a broker was given and say nothing of the rest: "your request for
    # a****n@example.com is confirmed". The others may still be held, so they get one follow-up naming only them.
    ALL_ADDRESSES = '\b(?:the |all |each of the |every )?(?:other )?(?:e-?mail )?addresses (?:you (?:named|listed|gave|provided|sent)|in your (?:message|request|letter|email))|\ball (?:of )?(?:your|the) (?:e-?mail )?addresses\b|\beach (?:e-?mail )?address\b'

    # Whether the reply names this address, written out or masked the way confirmation pages do (a****n@example.com).
    def self.names_address(text, address)
      local, _, domain = address.downcase.partition('@')
      return false if local.empty? || domain.empty?

      flat = text.to_s.downcase
      return true if flat.match?(rx('(?<![\w.+-])' + Regexp.escape(address.downcase) + '(?![\w-]|\.[\w-])'))

      masked = Regexp.escape(local[0]) + '[*•x.]{2,}' + (local.length > 1 ? Regexp.escape(local[-1]) : '') + '@' + Regexp.escape(domain) + '(?![\w-]|\.[\w-])'
      flat.match?(rx('(?<![\w.+-])' + masked))
    end

    # The addresses a confirmation leaves out: those it does not name, when it names some of them and not all.
    # A reply naming none of them, or saying it covers every address given, leaves none out.
    def self.left_out(profile, theirs, original)
      given = Person.lookup_emails(profile)
      # Only names still on the profile and already in the sent letter may go back out.
      listed = Util.splitlines(original).select { |line| line.strip.start_with?('Email address: ', 'Other email address: ') }
                   .map { |line| line.split(': ', 2)[1].to_s.downcase }
      given = given.select { |a| listed.include?(a.downcase) }
      named = given.select { |a| names_address(theirs, a) }
      return [] if given.size < 2 || named.empty? || named.size == given.size || theirs.to_s.match?(rx(ALL_ADDRESSES, Regexp::IGNORECASE))

      given.reject { |a| named.include?(a) }
    end

    # Record a broker's reply and say what to do. Returns the answer to send, if there is one.
    def self.read_reply(state, ref, text)
      profile = Person.need_profile(state)
      raise Errors::Oops, 'That reply is empty. Paste what the broker wrote.' if text.to_s.strip.empty?

      given = ref.to_s.strip
      ref = Util.pick(given, find_ref(state, text))
      if ref.empty?
        maybe = maybe_refs(state, text)
        raise Errors::Oops, 'I cannot tell which request this reply is about. Give the reference: it is in the subject line and looks like req-1a2b3c4d. ' +
                            (maybe.any? ? 'The reply names a company you wrote to, so it may answer: ' + maybe.map { |key| about(state, key) }.join('; ') + '.' :
                                          'Looking the company up by name shows the references of your letters to it.')
      end
      request = state['requests'][ref]
      raise Errors::Oops, 'No request with reference ' + ref + '.' unless request

      text = text.to_s[0, READ_LIMIT] # the reference was looked for in all of it; the rules read the first pages
      # Issue 113: a reference given by hand, for a reply that names only another broker's requests, is a mix-up of files
      # that would close the wrong request. One of the same broker's other requests is its own business.
      company = ->(key) { (state['brokers'][state['requests'][key]['broker']] || {}).fetch('name', state['requests'][key]['broker']) }
      named = text.downcase.scan(/req-[0-9a-f]{8}/).uniq.select { |key| state['requests'].key?(key) }
      if !given.empty? && named.any? && !named.include?(given) && named.all? { |key| state['requests'][key]['broker'] != request['broker'] }
        raise Errors::Oops, 'This reply names ' + named.map { |key| key + ' (' + company.call(key) + ')' }.join(', ') + ', not ' + given + ' (' + company.call(given) + '). ' \
                            'Nothing was recorded. Check that it is the right reply; if it does answer ' + given + ', take the other reference out of it and paste it again.'
      end
      noted = ''
      if request['state'] == 'draft'
        # Issue 96: the letter went from the send page and nobody told the tool, or it went once and was redrafted to a
        # new address the broker gave (sent_at is set then). A reply naming the request says it reached them, so it is
        # recorded as sent (an earlier sent_at is kept; the deadline counts from today) and read like any other reply.
        Tracker.mark_sent(state, [ref])
        noted = ' (It was still down as not sent. Their reply says it reached them, so it is recorded as sent now.)'
      end
      theirs = without_our_words(text, our_letters(state, request))
      broker, kind = state['brokers'][request['broker']], classify(theirs, state['learned'] || [])
      result = { 'ref' => ref, 'broker' => broker['name'], 'kind' => kind, 'meaning' => MEANING[kind] + noted, 'answer' => nil }
      settled = SETTLED[request['state']]
      settled = 'the opt-out was successful' if request['state'] == 'suppressed' && request['via'] == 'form'
      result['meaning'] += ' ' + Laws::REGULATOR[request['law']][1] if request['law'] == 'ley_7593' && Templates::ANSWERS.key?(kind) && !settled
      Records.log(request, 'Reply: ' + kind + '.')
      request['bounced_to'] = broker['email'] if kind == 'bounced'
      if kind == 'click_link' && !settled
        if theirs.match?(rx('\b(?:verification|confirmation) link (?:has expired|is (?:invalid|expired)|no longer works)\b', Regexp::IGNORECASE))
          result['meaning'] = 'The broker says the link no longer works.' + noted
        end
        result['meaning'] += ' If the link fails, run "formproblem ' + ref + ' broken".'
      end
      number = their_ref(text, theirs)
      if Util.present?(number) && number != request['their_ref'] # the first one stays theirs; a later one is kept in the log
        Records.log(request, 'Their reference: ' + number + '.')
        request['their_ref'] = number unless request.key?('their_ref')
        result['their_ref'] = request['their_ref']
      end
      if kind == 'unclear'
        result['meaning'] += ' Then teach me, so I read the next one myself: teach KIND "a few words from it". KIND is one of: ' + MEANING.keys.reject { |k| k == 'unclear' }.join(', ') + '.'
      end
      # A mail domain anyone can sign up at says nothing about who holds an address there: for a broker at gmail.com, any
      # gmail.com address in a reply would pass for theirs, and the letter would go to a stranger. Such a new address is
      # left for the person to check.
      broker_domain = Addresses.email_domain(broker['email'])
      broker_domain = '' if Inbound::SHARED_MAIL.include?(broker_domain)
      named = text.downcase.scan(rx('(?<![\w.+-])[\w.+-]+@[\w-]+(?:\.[\w-]+)+')).select do |a|
        kind == 'moved' && a != (broker['email'] || '').downcase && !broker_domain.empty? && Addresses.plain_domain(a) == broker_domain
      end
      # "Contact the right team: sales@..., billing@..., privacy@..." names many; the privacy one is ours, not the first.
      moved = named.find { |a| a.match?(rx('\A' + PRIVACY_INBOX)) } || named.first || ''
      # Their newer word makes what waits to go to them out of date (issues 49 and 50): a new excuse gets its own answer, and
      # "done", "nothing held", a bounce or a new address leaves nothing to send. "Received", a link to click or a reply
      # nobody can read changes nothing, so the mail waiting for them stays.
      out_of_date = !moved.empty? || %w[done no_record bounced].include?(kind) || Templates::ANSWERS.key?(kind)
      Records.clear_mail(state, ->(item) { item['ref'] == ref }, sent: false) if out_of_date # what they say now replaces it; it is set aside, never counted as sent
      if !moved.empty? # only an address on the broker's own domain is believed; anything else could be anyone
        broker['email'] = moved
        mine = Person.for_broker(profile, broker)
        if request['via'] == 'form'
          request.delete('via')
          subject, body = Tracker.write_letter(mine, broker, request['broker'], request['law'], ref, false, request['body'].include?(Templates::APP_ALL))
          request.merge!('subject' => subject, 'body' => body)
        end
        request.merge!('state' => 'draft', 'draft' => Outbound.write_draft(mine, moved, request['subject'], request['body'], ref, 'request'))
        result['meaning'] += ' The letter now goes to ' + moved + '. It is on your send page.'
      elsif Templates::ANSWERS.key?(kind) && settled
        # They already reported an outcome. A demand or "use our form" after that is most often
        # their autoreply again; reopening would answer it, then send the final notice and list them for a complaint
        # about a request they closed. It is logged and changes nothing.
        result['meaning'] = 'They already said ' + settled + ', so this changes nothing and nothing is sent. ' \
                            'It is most likely their automatic reply again. If they really want more from you, answer them yourself.'
        Records.log(request, 'Kept as ' + request['state'] + ': a later reply read as ' + kind + ' changes nothing.')
      elsif kind == 'use_form' && request['state'] != 'form' && (request['log'] || []).any? { |line| line.match?(/\bform submitted\b/i) }
        # Their form already went in, so a second "use our form" reply changes nothing. Such a reply is often a new copy
        # of their autoreply, and a move back to the forms page asks for the form twice and restarts the clock.
        result['meaning'] = 'They point to their web form again, but it was already submitted, so nothing changes.'
      elsif %w[use_form bounced].include?(kind) && Util.present?(Addresses.form_url(broker))
        # You are right here, so filling their form beats arguing about it by email: the form they named, not just their home page.
        request['email_body'] = request['body'] if kind == 'use_form' && request['via'] != 'form'
        request.merge!('state' => 'form', 'via' => 'form', 'body' => Templates.form_text(profile, request['law'], ref))
        link = kind == 'use_form' ? FormCheck.form_link(text, broker, Person.for_broker(profile, broker), ref) : '' # a link carrying your per-broker address is yours alone too
        unless link.empty?
          request.delete('form_check') if link != request['form_url']
          request['form_url'] = link
        end
        result['form'] = FormCheck.request_form(state, request)
        result['meaning'] += ' It is on your forms page now: run "forms". If it fails, run "formproblem ' + ref + ' broken".'
        set_aside = kind == 'use_form' ? FormCheck.strangers_forms(text, broker) : []
        if set_aside.any?
          result['meaning'] += ' Their reply also links a Google Form (' + set_aside.join(', ') + '). Anyone can make one and it is not the form their record names, ' \
                               'so I left it off your forms page. If you know it is theirs, run "checkform ' + ref + ' ' + set_aside[0] + '" to see what it asks first.'
        end
      elsif %w[done no_record bounced].include?(kind)
        # A receipt often repeats just the sender. Only an actual outcome can be partial.
        missing = if SETTLED.key?(kind) && !SETTLED.key?(request['state']) && Util.present?(request['sent_at']) &&
                     Util.present?(broker['email']) && request['via'] != 'form' && !request['answers'].include?('partial')
                    left_out(Person.for_broker(profile, broker), theirs, request['body'])
                  else
                    []
                  end
        if missing.any?
          subject, body = Templates.partial_letter(profile, broker, request, kind, missing)
          request['answers'] << 'partial'
          request.merge!('state' => 'answered', 'partial_body' => body)
          result['meaning'] += ' They named only some of the addresses. One follow-up asks about the rest.'
          draft = Records.queue(state, profile, broker, ref, 'answer-partial', subject, body)
          result['answer'] = { 'to' => broker['email'], 'subject' => subject, 'body' => body, 'draft' => draft, 'kind' => 'partial' }
          Records.log(request, 'Asked about the remaining email addresses.')
        else
          request['state'] = kind
        end
      elsif kind == 'suppressed' && !SETTLED.key?(request['state'])
        if request['via'] == 'form'
          Records.clear_mail(state, ->(item) { item['ref'] == ref }, sent: false)
          request['state'] = 'suppressed'
        elsif %w[sent acknowledged suppressed].include?(request['state']) || (request['state'] == 'answered' && request['answers'].any? { |k| k.start_with?('form_') })
          request['state'] = 'suppressed'
          result['meaning'] += ' The email request stays open for a deletion reply.'
        end
      elsif kind == 'received'
        request['state'] = 'acknowledged' if request['state'] == 'sent'
      elsif Templates::ANSWERS.key?(kind)
        if request['answers'].include?(kind) || request['answers'].include?('final_notice')
          # They said it twice. One final notice, then the regulator.
          request['state'] = 'refused'
          if request['answers'].include?('final_notice')
            result['meaning'] += ' You already sent the final notice. See "chase" for where to complain.'
          elsif Util.present?(Laws::REGULATOR[request['law']][0])
            subject, body = Templates.final_notice(profile, broker, request['law'], request)
            request['answers'] << 'final_notice'
            request['notice_due'] = Clock.now + Laws::NOTICE_DAYS * Clock::DAY
            draft = Util.present?(broker['email']) ? Records.queue(state, profile, broker, ref, 'final-notice', subject, body) : ''
            result['answer'] = { 'to' => broker.fetch('email', ''), 'subject' => subject, 'body' => body, 'draft' => draft, 'kind' => 'final_notice' }
            Records.log(request, 'Final notice written. They have ' + Laws::NOTICE_DAYS.to_s + ' days.')
          else
            result['meaning'] += ' ' + Laws::REGULATOR[request['law']][1]
          end
        else
          subject, body = Templates.answer_letter(profile, broker, request['law'], request, kind)
          request['answers'] << kind
          request['state'] = 'answered'
          draft = Util.present?(broker['email']) ? Records.queue(state, profile, broker, ref, 'answer-' + kind, subject, body) : ''
          result['answer'] = { 'to' => broker.fetch('email', ''), 'subject' => subject, 'body' => body, 'draft' => draft, 'kind' => kind }
          Records.log(request, 'Answer written (' + kind + ').')
        end
      end
      result
    end
  end
end
