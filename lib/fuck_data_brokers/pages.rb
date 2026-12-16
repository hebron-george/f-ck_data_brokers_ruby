# frozen_string_literal: true

require_relative 'formcheck'
require_relative 'person'
require_relative 'records'
require_relative 'storage'

module FuckDataBrokers
  # The send page and the forms page: plain HTML with copy buttons, no setup needed.
  module Pages
    module_function

    # A page that was written once is written again whenever what it shows changes, so it never offers a letter
    # that already went out, or one with details you have since changed.
    def refresh_pages(state)
      return if Util.blank?(state['profile'])

      { 'send.html' => method(:write_send_page), 'forms.html' => method(:write_forms_page) }.each do |name, write|
        write.call(state) if Storage.home.join('outbox', name).exist?
      end
    end

    # The copy buttons. Browsers differ: the modern clipboard can be missing or refused, so there is an older method
    # behind it, and if both fail the button says so and the letter is right there to select by hand.
    COPY_SCRIPT = '<script>document.addEventListener("click",function(e){var b=e.target,v=b.getAttribute&&b.getAttribute("data-copy");if(v===null||v===undefined)return;' \
                  'function done(){b.textContent="Copied"}' \
                  'function old(){var t=document.createElement("textarea");t.value=v;t.setAttribute("readonly","");t.style.position="fixed";t.style.top="0";t.style.opacity="0";' \
                  'document.body.appendChild(t);t.select();var ok=false;try{ok=document.execCommand("copy")}catch(x){}document.body.removeChild(t);' \
                  'if(ok)done();else b.textContent="Could not copy. Select the text below."}' \
                  'if(navigator.clipboard&&navigator.clipboard.writeText)navigator.clipboard.writeText(v).then(done,old);else old();});</script>'

    # Text made safe for a page and its attributes, as Python's html.escape makes it.
    def e(text)
      text.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;').gsub("'", '&#x27;')
    end

    # Percent-encoding as Python's urllib.parse.quote does it: letters, digits, _.-~ and / stay as they are.
    def quote(text, safe = '/')
      text.to_s.b.gsub(/[^A-Za-z0-9_.\-~#{Regexp.escape(safe)}]/n) { |byte| format('%%%02X', byte.ord) }
    end

    def gmail_link(to, subject, body)
      'https://mail.google.com/mail/?view=cm&fs=1&to=' + quote(to) + '&su=' + quote(subject) + '&body=' + quote(body)
    end

    # One page with every unsent email: a button that opens it in your mail program, and copy buttons if that fails.
    # Free, works with any mailbox, needs no password and no setup.
    def write_send_page(state)
      cards, items = [], Records.unsent(state)
      follow_ups = items.reject { |item| item['label'] == 'request' }.map { |item| item['ref'] }
      items.each do |item|
        to, subject, body = item['to'], item['subject'], item['body']
        if Util.present?(state['simplelogin'])
          cards << '<section><h2>' + e(item['broker']) + ' <small>' + e(item['ref']) + '</small></h2>' \
                   '<p>Use <code>send</code> for SimpleLogin. Opening a draft manually sends directly to the broker.</p>' \
                   '<p>' + e(subject) + '</p><pre>' + e(body) + '</pre></section>'
          next
        end
        link, paste = mail_link(to, subject, body)
        # A mail link cannot choose the From address, and the letter says which one it is written from
        sender = Person.for_broker(state['profile'], state['brokers'][state['requests'][item['ref']]['broker']])['email']
        own = sender == state['profile']['email'] ? '' : '<p><b>From:</b> ' + e(sender) + ' <button data-copy="' + e(sender) + '">Copy from address</button></p>'
        kind = item['label'] == 'request' ? '' : ' <small>' + e(Records.mail_label(item['label'])) + '</small>'
        # Several emails for one request: REF:LABEL is what sent and skip take for this one.
        name = item['ref'] + (follow_ups.count(item['ref']) > 1 && item['label'] != 'request' ? ':' + item['label'] : '')
        cards << '<section><h2>' + e(item['broker']) + ' <small>' + e(name) + '</small>' + kind + '</h2>' +
                 own + '<p><a class="go" href="' + e(link) + '">Open in my mail app</a> ' \
                 '<a class="go" href="' + e(gmail_link(to, subject, body)) + '" target="_blank" rel="noopener">Open in Gmail</a></p>' +
                 (paste ? '<p><strong>This letter is too long for some mail apps to open in one go.</strong> If it opens empty, press Copy letter and paste it in.</p>' : '') +
                 '<p>Or copy and paste: <button data-copy="' + e(to) + '">Copy address</button> <button data-copy="' + e(subject) + '">Copy subject</button> ' \
                 '<button data-copy="' + e(body) + '">Copy letter</button></p><pre>' + e(body) + '</pre></section>'
      end
      if Util.present?(state['simplelogin'])
        return write_page('send.html', 'Letters to send', 'letters to send', 'SimpleLogin is on. Review these letters, then run <code>send</code>.', cards)
      end

      write_page('send.html', 'Letters to send', 'letters to send', 'Each button opens a ready letter in your own email. Press send, then come back for the next one. ' \
                 'If "Open in my mail app" does nothing, use the copy buttons and paste the letter into the mail you use in your browser. ' \
                 'When you are done, run <code>sent all</code> so the clock starts (in the menu: &quot;' + MENU_SEND + '&quot;, then yes). To leave one out, run <code>skip</code> with its reference first.', cards)
    end

    PAGE = '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>%s</title>' \
           '<style>html{background:#fff;color-scheme:light}body{background:#fff;color:#000;font:16px/1.5 system-ui,sans-serif;max-width:46rem;margin:2rem auto;padding:0 1rem}section{border-top:2px solid #000;padding:1rem 0}' \
           'pre{white-space:pre-wrap;background:#f4f4f4;padding:1rem}small{font-weight:400;color:#555}.go,button{display:inline-block;margin:.2rem .3rem .2rem 0;padding:.5rem .8rem;' \
           'border:2px solid #000;background:#fff;color:#000;text-decoration:none;font:inherit;cursor:pointer}.go{background:#000;color:#fff}</style><h1>%d %s</h1><p>%s</p>%s'

    def write_page(name, title, heading, intro, cards)
      path = Storage.outbox(name)
      Storage.private_output(path) { |page| page.write((format(PAGE, title, cards.size, heading, intro, cards.join) + COPY_SCRIPT).b) }
      path.to_s
    end

    def mailto(to, subject, body)
      'mailto:' + quote(to) + '?subject=' + quote(subject) + '&body=' + quote(body)
    end

    MAILTO_LIMIT = 1900 # some mail programs cut a longer link short, and a letter cut in half is worse than none
    # The menu step that records what you sent from these pages; someone in the menu cannot type "sent" (issue #96).
    MENU_SEND = 'Send reviewed letters by email'

    # The link behind "Open in my mail app". Returns it and whether the letter has to be pasted in by hand.
    def mail_link(to, subject, body)
      full = mailto(to, subject, body)
      return [full, false] if full.length <= MAILTO_LIMIT

      ['mailto:' + quote(to) + '?subject=' + quote(subject), true]
    end

    def write_forms_page(state)
      profile, cards = Person.need_profile(state), []
      location_buttons = [%w[city locality], %w[region region], ['country', 'country or territory']].select { |key, _| Util.present?(profile[key]) }
                                                                                                    .map { |key, label| '<button data-copy="' + e(profile[key]) + '">Copy ' + label + '</button> ' }.join
      state['requests'].each_value do |request|
        next unless Records.form_waiting(request)

        broker = state['brokers'][request['broker']]
        kind = Util.present?(request['reminded']) ? ' <small>reminder</small>' : ''
        emails = Person.lookup_emails(profile).each_with_index.map { |address, n| '<button data-copy="' + e(address) + '">Copy ' + (n.positive? ? 'other ' : '') + 'email</button> ' }.join
        cards << '<section><h2>' + e(broker['name']) + ' <small>' + e(request['ref']) + '</small>' + kind + '</h2>' \
                 '<p><a class="go" href="' + e(FormCheck.request_form(state, request)) + '" target="_blank" rel="noopener noreferrer">Open their form</a></p>' +
                 (request['form_check'] ? '<p><b>What it asks:</b> ' + e(request['form_check']['meaning']) + '</p>' : '') +
                 '<p>Paste as needed: <button data-copy="' + e(profile['name']) + '">Copy name</button> ' +
                 emails + location_buttons + '<button data-copy="' + e(request['body']) + '">Copy request text</button></p>' \
                 '<pre>' + e(request['body']) + '</pre></section>'
      end
      write_page('forms.html', 'Forms to fill in', 'brokers that hide behind a form', 'These ones will not act on an email, so you fill in their form. Open it, pick "delete" and "do not sell or share", ' \
                 'paste your details, do their CAPTCHA, submit. Give them only what is on this page. If a form demands a photo of your ID, close the tab ' \
                 'and run <code>noid</code> with that reference: the request carries on without the form. ' \
                 'For a broken form or verification link, run <code>formproblem REF broken</code>. To decline other required personal details, run ' \
                 '<code>formproblem REF details</code>. Replace REF with the reference beside the broker. ' \
                 'When you are done, run <code>sent</code> with the references you submitted (in the menu: &quot;' + MENU_SEND + '&quot;, then yes).', cards)
    end
  end
end
