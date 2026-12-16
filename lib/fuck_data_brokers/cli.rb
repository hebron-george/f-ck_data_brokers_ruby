# frozen_string_literal: true

require_relative 'commands'
require_relative 'errors'
require_relative 'mcp_server'
require_relative 'menu'
require_relative 'prompts'
require_relative 'registry'
require_relative 'replies'
require_relative 'roster'
require_relative 'simplelogin'
require_relative 'storage'
require_relative 'tracker'

module FuckDataBrokers
  # The command line: every command, its options, and the entry point.
  module CLI
    PROG = 'fuck_data_brokers'
    DESCRIPTION = 'Make data brokers delete you. Run with no command for the menu.'
    EPILOG = 'Set FDB_HOME to choose the folder for your records, drafts and pages. The default is ~/.fuck_data_brokers.'

    # Every command: its name, what it does, and what it takes. A name that starts with -- is an option; any other a
    # positional argument. nargs: '?' for one that may be left out, '+' for one or more, 2 for exactly two.
    COMMANDS = [
      ['setup', 'tell it who you are or configure mail', [
        ['--mail', { choices: %w[smtp bridge graph gmail clear], help: 'configure SMTP and IMAP, Proton Mail Bridge or OAuth, or clear saved settings' }],
        ['--simplelogin', { metavar: 'auto|ID|off', help: 'send through a new SimpleLogin alias per broker, a specific alias ID, or switch off' }],
        ['--remember', { action: :store_true, help: 'save mail credentials in the system password manager' }]
      ]],
      ['brokers', 'download the public list of data brokers', []],
      ['add', 'add one broker by hand', [['name', {}], ['email', {}], ['website', { nargs: '?', default: '' }]]],
      ['letters', 'write deletion letters as drafts', [['--limit', { type: :int, default: 20 }], ['--match', { default: '', help: 'only brokers whose name contains this text' }],
                                                       ['--everything', { action: :store_true, help: 'for a platform you name with --match: ask for all of it, your account included' }]]],
      ['apps', 'social media, shops and big tech (app-*): view their pages, or turn app-* emails off/on',
       [['text', { nargs: '?', default: '', help: 'part of a platform name, or "off" / "on" to toggle avoiding new app-* letters and forms' }],
        ['--off', { action: :store_true, help: 'avoid all app-* platforms: never draft new letters or forms for any app-* entry' }],
        ['--on', { action: :store_true, help: 'allow app-* platforms when named with --match' }]]],
      ['find', 'look through the broker list by name', [['text', { nargs: '?', default: '' }]]],
      ['list', 'every request on one line, with the broker\'s own number for it',
       [['text', { nargs: '?', default: '', help: 'only companies whose name contains this text' }], ['--page', { type: :int, default: 1 }],
        ['--hide', { action: :store_true, help: 'leave out the companies and their numbers, to share the list' }],
        ['--theirs', { nargs: 2, metavar: %w[REF NUMBER], help: 'note the broker\'s own number for a request by hand' }]]],
      ['skip', 'never write to brokers whose name contains this text; with a req-... reference, leave out the broker of an unsent first letter, or set aside what waits to go for that request (REF:LABEL for one of several)',
       [['text', {}], ['--undo', { action: :store_true, help: 'stop skipping them' }]]],
      ['business', 'companies that sell work contacts: off unless you turn it on', [['switch', { nargs: '?', default: '', choices: ['', 'on', 'off'] }]]],
      ['noid', 'a form demanded your ID: carry the request on without it', [['ref', {}]]],
      ['formproblem', 'draft a follow-up for a broken form or verification link, decline extra details, or resume a form on hold',
       [['ref', {}], ['reason', { choices: %w[broken details retry] }]]],
      ['checkform', 'read a broker\'s form and say what it would take from you, before you fill it',
       [['ref', {}], ['url', { nargs: '?', default: '', help: 'another page of their form, if the one on record is wrong' }]]],
      ['send', 'send the drafts from your own mailbox', [['--limit', { type: :int, default: 20 }]]],
      ['forms', 'brokers with no email: their form and your details, ready to paste', [['--limit', { type: :int, default: 10 }], ['--match', { default: '', help: 'only brokers whose name contains this text' }]]],
      ['update-list', '(maintainers) write the bundled brokers.json',
       [['file', { nargs: '?', default: -> { Registry.bundled_list.to_s } }],
        ['--from', { dest: 'files', action: :append, metavar: 'KEY=FILE', help: 'a registry file downloaded by hand, for example or=oregon.csv' }]]],
      ['sent', 'record that you sent drafts yourself', [['refs', { nargs: '+', help: 'references, or "all"; REF:LABEL when several emails wait for one request' }]]],
      ['reply', 'read a broker reply and get your answer', [['ref', { nargs: '?', help: 'the req-... reference; leave out if the reply contains it' }], ['file', { nargs: '?', help: 'file with the reply text; otherwise paste it' }]]],
      ['chase', 'reminders and complaint routes', []], ['share', 'print what you taught it, with nothing about you in it, to post as an issue', []],
      ['teach', 'it misread a reply: tell it what a few words meant, and it reads the next one itself', [['kind', {}], ['phrase', {}]]],
      ['auto', 'the whole routine in one command; put it on a schedule',
       [['--limit', { type: :int, default: 20, help: 'how many new letters each run (default 20)' }], ['--send', { action: :store_true, help: 'also send using configured mail credentials' }],
        ['--inbox', { action: :store_true, help: 'also read replies from your mailbox' }]]],
      ['inbox', 'read the brokers\' replies straight from your own mailbox; it only looks', []],
      ['update', 'which version this is, and how to get a newer one; it changes nothing itself', []],
      ['password', 'is a password of yours in a known leak? only 5 characters of its fingerprint leave your computer', []],
      ['status', 'where things stand', []], ['more', 'free official steps beyond brokers, for where you live', []], ['mcp', 'run as an MCP server for your AI', []]
    ].freeze

    # A command line that does not parse: the message goes to stderr with the usage, and the run ends with code 2.
    class UsageError < StandardError
      attr_reader :usage

      def initialize(usage, message)
        @usage = usage
        super(message)
      end
    end

    module_function

    def main(argv = nil)
      run_cli(argv)
    rescue Errors::QuitRequested
      0
    end

    def dest(flag, options)
      options.fetch(:dest, flag.sub(/\A-+/, '').tr('-', '_'))
    end

    def metavar(flag, options)
      return options[:metavar] if options[:metavar].is_a?(String)
      return '{' + options[:choices].join(',') + '}' if options[:choices]

      flag.start_with?('-') ? dest(flag, options).upcase : flag
    end

    def usage_of(name, takes)
      parts = ['-h']
      takes.each do |flag, options|
        next unless flag.start_with?('-')

        shown = if options[:action] then flag
                elsif options[:nargs] == 2 then flag + ' ' + Array(options[:metavar]).join(' ')
                else flag + ' ' + metavar(flag, options)
                end
        parts << shown
      end
      words = parts.map { |part| '[' + part + ']' }
      takes.each do |flag, options|
        next if flag.start_with?('-')

        shown = metavar(flag, options)
        words << case options[:nargs]
                 when '?' then '[' + shown + ']'
                 when '+' then shown + ' [' + shown + ' ...]'
                 else shown
                 end
      end
      'usage: ' + PROG + ' ' + name + ' ' + words.join(' ')
    end

    def top_usage
      'usage: ' + PROG + ' [-h] [--version] {' + COMMANDS.map(&:first).join(',') + '} ...'
    end

    def top_help
      lines = [top_usage, '', DESCRIPTION, '', 'positional arguments:', '  {' + COMMANDS.map(&:first).join(',') + '}']
      COMMANDS.each { |name, text, _| lines << '    ' + name.ljust(20) + text }
      lines += ['', 'options:', '  -h, --help            show this help message and exit', "  --version             show program's version number and exit", '', EPILOG]
      lines.join("\n")
    end

    def command_help(name, text, takes)
      lines = [usage_of(name, takes), '', text]
      positional = takes.reject { |flag, _| flag.start_with?('-') }
      if positional.any?
        lines += ['', 'positional arguments:']
        positional.each { |flag, options| lines << '  ' + metavar(flag, options).ljust(20) + options.fetch(:help, '') }
      end
      lines += ['', 'options:', '  -h, --help            show this help message and exit']
      takes.select { |flag, _| flag.start_with?('-') }.each do |flag, options|
        shown = options[:action] ? flag : flag + ' ' + (options[:nargs] == 2 ? Array(options[:metavar]).join(' ') : metavar(flag, options))
        lines << '  ' + shown.ljust(20) + ' ' + options.fetch(:help, '')
      end
      lines.join("\n")
    end

    def default_of(options)
      value = options[:default]
      value.respond_to?(:call) ? value.call : value
    end

    def convert(usage, flag, options, value)
      if options[:type] == :int
        text = value.strip
        raise UsageError.new(usage, 'argument ' + flag + ": invalid int value: '" + value + "'") unless text.match?(/\A[-+]?\d+(?:_\d+)*\z/)

        value = Integer(text.delete('_'), 10)
      end
      if options[:choices] && !options[:choices].include?(value)
        raise UsageError.new(usage, 'argument ' + flag + ": invalid choice: '" + value.to_s + "' (choose from " + options[:choices].map { |c| "'" + c + "'" }.join(', ') + ')')
      end
      value
    end

    # The arguments of one command, as argparse reads them: a Hash from each name to its value.
    def parse_command(name, text, takes, argv)
      usage = usage_of(name, takes)
      args = { 'command' => name }
      options = takes.select { |flag, _| flag.start_with?('-') }
      options.each do |flag, opts|
        args[dest(flag, opts)] = if opts[:action] == :store_true then false
                                 elsif opts[:action] == :append then (default_of(opts) || []).dup
                                 else default_of(opts)
                                 end
      end
      positional, rest = [], argv.dup
      while (word = rest.shift)
        if word == '--'
          positional.concat(rest)
          break
        end
        if word.start_with?('-') && word.length > 1 && !word.match?(/\A-\d+\z|\A-\d*\.\d+\z/)
          if %w[-h --help].include?(word)
            puts command_help(name, text, takes)
            exit 0
          end
          given, inline = word.split('=', 2)
          found = options.select { |flag, _| flag == given }
          found = options.select { |flag, _| flag.start_with?(given) } if found.empty? && given.start_with?('--')
          raise UsageError.new(usage, 'unrecognized arguments: ' + word) if found.empty?
          if found.size > 1
            raise UsageError.new(usage, 'ambiguous option: ' + given + ' could match ' + found.map(&:first).join(', '))
          end

          flag, opts = found[0]
          key = dest(flag, opts)
          if opts[:action] == :store_true
            raise UsageError.new(usage, 'argument ' + flag + ': ignored explicit argument ' + "'" + inline + "'") if inline

            args[key] = true
            next
          end
          count = opts[:nargs].is_a?(Integer) ? opts[:nargs] : 1
          values = inline ? [inline] : []
          values << rest.shift while values.size < count && rest.any? && !(rest[0].start_with?('-') && rest[0].length > 1 && !rest[0].match?(/\A-\d/))
          if values.size < count
            raise UsageError.new(usage, 'argument ' + flag + ': expected ' + (count == 1 ? 'one argument' : count.to_s + ' arguments'))
          end

          values = values.map { |value| convert(usage, flag, opts, value) }
          if opts[:action] == :append
            args[key] << values[0]
          else
            args[key] = opts[:nargs].is_a?(Integer) ? values : values[0]
          end
        else
          positional << word
        end
      end
      specs = takes.reject { |flag, _| flag.start_with?('-') }
      specs.each_with_index do |(flag, opts), index|
        later = specs[(index + 1)..].sum { |_, o| ['?'].include?(o[:nargs]) ? 0 : 1 }
        args[flag] = case opts[:nargs]
                     when '?' then positional.size > later ? convert(usage, flag, opts, positional.shift) : default_of(opts)
                     when '+'
                       taken = positional.shift([positional.size - later, 0].max)
                       taken.empty? ? nil : taken.map { |value| convert(usage, flag, opts, value) }
                     else positional.empty? ? nil : convert(usage, flag, opts, positional.shift)
                     end
      end
      missing = specs.select { |flag, opts| opts[:nargs] != '?' && args[flag].nil? }.map(&:first)
      raise UsageError.new(usage, 'the following arguments are required: ' + missing.join(', ')) if missing.any?
      raise UsageError.new(usage, 'unrecognized arguments: ' + positional.join(' ')) if positional.any?

      args
    end

    def parse(argv)
      rest = argv.dup
      while (word = rest.shift)
        case word
        when '-h', '--help'
          puts top_help
          exit 0
        when '--version'
          puts Commands.version_line
          exit 0
        when /\A-/
          raise UsageError.new(top_usage, 'unrecognized arguments: ' + word)
        else
          found = COMMANDS.find { |name, _, _| name == word }
          unless found
            raise UsageError.new(top_usage, "argument command: invalid choice: '" + word + "' (choose from " + COMMANDS.map { |name, _, _| "'" + name + "'" }.join(', ') + ')')
          end

          return parse_command(*found, rest)
        end
      end
      { 'command' => nil }
    end

    # A console that cannot print a broker's fancy apostrophe must not crash the tool.
    def forgiving_output
      [$stdout, $stderr].each do |stream|
        encoding = stream.external_encoding
        next if encoding.nil? || encoding == Encoding::UTF_8

        stream.set_encoding(encoding, Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '?')
      rescue StandardError
        nil
      end
    end

    def run_cli(argv = nil)
      argv = ARGV if argv.nil?
      begin
        args = parse(argv.map(&:to_s))
      rescue UsageError => e
        warn e.usage
        warn PROG + ': error: ' + e.message
        exit 2
      end
      forgiving_output
      command = args['command']
      return Menu.menu if command.nil?
      return MCPServer.mcp_serve if command == 'mcp'
      return Commands.do_update_list(args['file'], args['files']) if command == 'update-list'
      return Commands.attempt(command == 'update' ? Commands.method(:do_update) : Commands.method(:do_password)) if %w[update password].include?(command) # touch no state

      begin
        Storage.one_at_a_time { run_command(args) }
      rescue Errors::Oops => e # another run is at work, or the state file cannot be read
        puts e.message
        1
      end
    end

    def run_command(args)
      state = Storage.load
      command = args['command']
      Roster.keep_current(state) unless %w[brokers auto].include?(command) # these two bring the list up to date themselves, and say what came new
      if command == 'setup' && !args['simplelogin'].nil?
        raise Errors::Oops, 'Configure your mailbox and SimpleLogin in separate setup commands.' if args['mail'] || args['remember']

        SimpleLogin.configure(state, args['simplelogin'])
        Storage.save(state)
        return 0
      end
      run = {
        'setup' => -> { Commands.do_setup(state, args['mail'], args['remember']) }, 'brokers' => -> { Commands.do_import(state) }, 'chase' => -> { Commands.do_chase(state) },
        'status' => -> { Prompts.show(Tracker.status(state)) }, 'more' => -> { Commands.do_more(state) },
        'add' => -> { puts 'Added ' + Roster.add_broker(state, args['name'], args['email'], args['website']) },
        'letters' => -> { Commands.do_letters(state, args['limit'], args['match'], args['everything']) }, 'apps' => -> { Commands.do_apps(state, args['text'], args['off'], args['on']) },
        'find' => -> { Commands.do_find(state, args['text']) }, 'list' => -> { Commands.do_list(state, args['text'], args['page'], args['hide'], args['theirs']) },
        'skip' => -> { Commands.do_skip(state, args['text'], args['undo']) }, 'business' => -> { Commands.do_business(state, args['switch']) },
        'noid' => -> { Commands.do_noid(state, args['ref']) }, 'checkform' => -> { Commands.do_checkform(state, args['ref'], args['url']) },
        'send' => -> { Commands.do_send(state, args['limit']) }, 'forms' => -> { Commands.do_forms(state, args['limit'], args['match']) },
        'formproblem' => -> { Commands.do_form_problem(state, args['ref'], args['reason']) },
        'sent' => -> { puts 'Marked as sent: ' + Tracker.record_sent(state, args['refs']).join(', ').then { |done| done.empty? ? 'nothing' : done } },
        'reply' => -> { Commands.do_reply(state, args['ref'], args['file']) }, 'auto' => -> { Commands.do_auto(state, args['limit'], args['send'], args['inbox']) },
        'inbox' => -> { Commands.do_inbox(state) },
        'teach' => lambda {
          puts 'Learned. Rules you taught it: ' + Replies.teach(state, args['kind'], args['phrase'])['rules_you_taught'].to_s + '. Run "share" to give them to everyone.'
        },
        'share' => -> { puts Replies.share(state).join("\n").then { |text| text.empty? ? 'Nothing taught yet.' : text } }
      }
      code = Commands.attempt(run[command])
      Storage.save(state)
      code
    end
  end
end
