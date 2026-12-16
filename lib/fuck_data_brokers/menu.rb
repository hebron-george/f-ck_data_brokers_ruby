# frozen_string_literal: true

require_relative 'commands'
require_relative 'intro'
require_relative 'pages'
require_relative 'prompts'
require_relative 'roster'
require_relative 'storage'
require_relative 'tracker'

module FuckDataBrokers
  # Manual mode, for humans: the paged menu.
  module Menu
    BANNER = <<~TEXT

      Fuck Data Brokers
      Because "We value your privacy" is the funniest thing a data broker ever wrote.
    TEXT
                .gsub(/^(?=\S)/, '  ')

    MENU = [['setup', 'Set up or edit my details', ->(state) { Commands.do_setup(state) }], ['brokers', 'Browse brokers by region', ->(state) { Commands.browse_brokers(state) }],
            ['letters', 'Prepare deletion letters for review', ->(state) { Commands.do_letters(state) }],
            ['send', Pages::MENU_SEND, ->(state) { Commands.send_menu(state) }], ['forms', 'Brokers with only a web form', ->(state) { Commands.do_forms(state) }],
            ['reply', 'A broker answered. What now?', ->(state) { Commands.do_reply(state) }], ['chase', 'Chase the quiet ones, complain about the rest', ->(state) { Commands.do_chase(state) }],
            ['status', 'Where things stand', ->(state) { Prompts.show(Tracker.status(state)) }], ['more', 'More you can do for free', ->(state) { Commands.do_more(state) }],
            ['inbox', 'Read their replies from my mailbox', ->(state) { Commands.do_inbox(state) }],
            ['apps', 'Social media, shops and big tech: pages, or turn app emails off', ->(state) { Commands.apps_menu(state) }],
            ['business', 'Sellers of work contacts: write to them too?', ->(state) { Commands.do_business(state) }],
            ['update', 'Is there a newer version?', -> { Commands.do_update }], ['password', 'Is my password in a leak?', -> { Commands.do_password }],
            ['formproblem', 'A form or verification link failed or asks for more details', ->(state) { Commands.do_form_problem(state) }]].freeze

    PAGES = [[0, 4, 'Get started'], [4, 8, 'Manage requests'], [8, MENU.size, 'More tools']].freeze

    module_function

    def menu
      begin
        Intro.show_first_run_agent
      rescue Interrupt # Ctrl+C skips the intro, not the tool; its own ensure gives the cursor back
        puts
      end
      puts BANNER
      page = 0
      loop do
        start, finish, title = PAGES[page]
        puts "\n" + title + ' (' + (page + 1).to_s + '/' + PAGES.size.to_s + ')'
        (start...finish).each { |number| puts '  ' + (number + 1).to_s + '. ' + MENU[number][1] }
        navigation = (page.positive? ? 'B. Back   ' : '') + (page < PAGES.size - 1 ? 'F. Forward   ' : '')
        puts '  ' + navigation + '0. Quit (Ctrl+Q)'
        begin
          choice = Prompts.read_prompt('Choose an option: ').strip.downcase
        rescue EOFError, Interrupt
          puts
          return
        end
        number = Prompts.menu_number(choice, MENU.size)
        if number&.zero? || %w[q quit].include?(choice)
          return if Prompts.confirm_quit

          next
        end
        if %w[b back f forward].include?(choice)
          target = page + (%w[b back].include?(choice) ? -1 : 1)
          if target.between?(0, PAGES.size - 1)
            page = target
          else
            puts 'Already on the ' + (target.negative? ? 'first' : 'last') + ' page.'
          end
          next
        end
        if number.nil?
          keys = [['B', page.positive?], ['F', page < PAGES.size - 1]].select(&:last).map { |key, _| ', ' + key }.join
          puts 'Choose a listed number' + keys + ' or 0.'
          next
        end
        name, _, action = MENU[number - 1]
        turn = lambda do
          next action.call if %w[update password].include?(name) # neither command uses the state

          Storage.one_at_a_time do
            state = Roster.keep_current(Storage.load)
            Commands.attempt(-> { action.call(state) }, "\n")
            Storage.save(state)
          end
        end
        Commands.attempt(turn, "\n") # another run at work, or a state file that cannot be read, is said in plain words too
      end
    end
  end
end
