# frozen_string_literal: true

require 'io/console'
require_relative 'errors'
require_relative 'util'

module FuckDataBrokers
  # Reading and printing at the console: prompts, arrow keys and Ctrl+Q on Windows and POSIX.
  module Prompts
    module_function

    # One line typed at the prompt, as Python's input() reads it. EOFError when there is nothing left to read.
    def input(prompt = '')
      $stdout.print(prompt)
      $stdout.flush
      line = $stdin.gets
      raise EOFError if line.nil?

      line.chomp
    end

    # A line typed without showing it.
    def getpass(prompt = 'Password: ')
      return input(prompt) unless $stdin.respond_to?(:noecho) && $stdin.tty?

      $stdout.print(prompt)
      $stdout.flush
      line = $stdin.noecho(&:gets)
      $stdout.puts
      raise EOFError if line.nil?

      line.chomp
    end

    def confirm_quit
      %w[y yes].include?(input('Are you sure you want to quit? [y/N] ').strip.downcase)
    rescue Interrupt, EOFError
      false
    end

    def interactive?
      $stdin.tty? && $stdout.tty?
    end

    def read_prompt(prompt, secret: false)
      return secret ? getpass(prompt) : input(prompt) unless interactive?

      # Read one key at a time so Ctrl+Q works before Enter, including in a password field.
      answer = []
      loop do
        $stdout.print(prompt + (secret ? '' : answer.join))
        $stdout.flush
        quit = $stdin.raw(intr: false) do
          loop do
            ch = key
            if ["\r", "\n"].include?(ch)
              $stdout.print("\r\n")
              return answer.join
            end
            if ch == "\x11"
              $stdout.print("\r\n")
              break true
            end
            raise Interrupt if ch == "\x03"
            raise EOFError if ['', "\x04", "\x1a"].include?(ch)

            if ch == "\e"
              if $stdin.wait_readable(0.03) && ['[', 'O'].include?(key)
                loop do
                  tail = key
                  break if tail.empty? || tail.between?('@', '~')
                end
              end
            elsif ["\b", "\x7f"].include?(ch) && answer.any?
              answer.pop
              unless secret
                $stdout.print("\b \b")
                $stdout.flush
              end
            elsif ch.match?(/[[:print:]]/) || ["‌", "‍", " ", " "].include?(ch)
              answer << ch
              unless secret
                $stdout.print(ch)
                $stdout.flush
              end
            end
          end
        end
        raise Errors::QuitRequested if quit && confirm_quit
      end
    end

    # One whole character from the keyboard, byte by byte so no escape sequence is swallowed; '' at the end of input.
    def key
      bytes = +''.b
      loop do
        byte = begin
          $stdin.readpartial(1)
        rescue EOFError
          return ''
        end
        bytes << byte
        text = bytes.dup.force_encoding(Encoding::UTF_8)
        return text if text.valid_encoding?
        return "�" if bytes.bytesize >= 4
      end
    end

    def ask(prompt, default = '')
      answer = read_prompt(prompt + (default.to_s.empty? ? '' : ' [' + default + ']') + ': ').strip
      answer.empty? ? default : answer
    end

    def show(value)
      puts Util.to_json(value)
    end

    # Accept decimal digits from any script without converting unbounded input.
    def menu_number(text, maximum)
      return nil unless Util.decimal?(text)

      number = 0
      text.each_char do |digit|
        number = number * 10 + Util.digit_value(digit)
        return nil if number > maximum
      end
      number
    end

    # A Windows console draws colour and moves the cursor once asked to (Windows 10 and later; VS Code's terminal too).
    def windows_colour
      require 'fiddle'
      kernel = Fiddle.dlopen('kernel32')
      handle = Fiddle::Function.new(kernel['GetStdHandle'], [Fiddle::TYPE_INT], Fiddle::TYPE_VOIDP).call(-11)
      mode = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
      get = Fiddle::Function.new(kernel['GetConsoleMode'], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
      set = Fiddle::Function.new(kernel['SetConsoleMode'], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT], Fiddle::TYPE_INT)
      return false if get.call(handle, mode).zero?

      !set.call(handle, mode[0, 4].unpack1('L') | 4).zero? # 4: ENABLE_VIRTUAL_TERMINAL_PROCESSING
    rescue LoadError, StandardError
      false
    end
  end
end
