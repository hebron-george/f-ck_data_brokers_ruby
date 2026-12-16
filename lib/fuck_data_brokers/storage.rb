# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'pathname'
require 'securerandom'
require_relative 'errors'
require_relative 'util'

module FuckDataBrokers
  # Where the tool keeps your things: one state file and an outbox folder in your home, and the lists shipped with it.
  module Storage
    # The lists shipped with the tool: brokers.json, more_brokers.json, platforms.json and learned.json.
    DATA = Pathname.new(__dir__).join('data').expand_path

    WINDOWS = Gem.win_platform?

    module_function

    # Resolve parent links such as /var on macOS while keeping the chosen data folder itself free of links.
    def configured_home(value)
      requested = Pathname.new(value)
      if !requested.absolute? || requested.basename.to_s.empty? || requested.root? || requested.each_filename.include?('..')
        raise Errors::Oops, 'Give FDB_HOME a full path without parent steps (..).'
      end

      parent = real_path(requested.dirname.to_s)
      resolved = real_path(requested.to_s)
      unless resolved.start_with?(File.join(parent, '')) && Pathname.new(resolved) == Pathname.new(parent).join(requested.basename)
        raise Errors::Oops, 'Set FDB_HOME to the actual path instead of a link.'
      end

      Pathname.new(resolved)
    end

    # The path with every link in it followed, as far as the parts that exist go.
    def real_path(path)
      File.realpath(path)
    rescue SystemCallError
      parent = File.dirname(path)
      parent == path ? path : File.join(real_path(parent), File.basename(path))
    end

    # Never follow a link or Windows junction to a different profile, even to change permissions.
    def private_folder(path, keep_mode: false)
      begin
        info = File.lstat(path)
      rescue Errno::ENOENT
        FileUtils.mkdir_p(path.dirname)
        begin
          Dir.mkdir(path, 0o700)
          return path
        rescue Errno::EEXIST
          info = File.lstat(path)
        end
      end
      raise Errors::Oops, 'Use a real folder for your data. Check the folder or link at ' + path.to_s if !info.directory? || info.symlink?

      unless WINDOWS
        if info.uid != Process.euid || (keep_mode && (info.mode & 0o022).positive?)
          raise Errors::Oops, 'Use a folder you own that other accounts cannot write to. Check ' + path.to_s
        end
        File.chmod(0o700, path) if !keep_mode && (info.mode & 0o7777) != 0o700
      end
      path
    end

    def home
      chosen = ENV['FDB_HOME']
      return private_folder(configured_home(chosen), keep_mode: true) if chosen && !chosen.empty?

      private_folder(Pathname.new(Dir.home).join('.fuck_data_brokers'))
    end

    # The state and its lock must belong to this profile. A broken link is not a fresh start.
    def record_file(name)
      path = home.join(name)
      begin
        info = File.lstat(path)
      rescue Errno::ENOENT
        return path
      end
      raise Errors::Oops, 'Expected a regular file with no links at ' + path.to_s if !info.file? || info.nlink > 1

      path
    end

    # Write a new private file beside its destination. Never truncate a file through an old link.
    def private_output(path)
      path = Pathname.new(path)
      temporary = path.dirname.join('.tmp' + SecureRandom.hex(8))
      begin
        File.open(temporary, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600) { |output| yield output }
        File.rename(temporary, path)
      rescue Exception # rubocop:disable Lint/RescueException
        FileUtils.rm_f(temporary)
        raise
      end
    end

    # Your state, as the last run left it. A file that is there but cannot be read is never treated as a fresh start:
    # that would forget every letter that went out, and write them all again.
    def load
      file = record_file('state.json')
      return { 'profile' => nil, 'brokers' => {}, 'requests' => {} } unless file.exist?

      state = begin
        JSON.parse(File.read(file, encoding: 'UTF-8'))
      rescue JSON::ParserError, ArgumentError, EncodingError
        nil
      end
      state = damaged(file, file.sub_ext('.bak')) unless state.is_a?(Hash)
      { 'profile' => nil, 'brokers' => {}, 'requests' => {} }.each { |key, empty| state[key] = empty unless state.key?(key) }
      state
    end

    # state.json is there and is not a state: cut short, emptied, or overwritten by something else. `backup` is the copy
    # of the state as it was one save earlier, if a save has been made since this version was installed (check
    # backup.exist?). Return the state to carry on with, or raise Errors::Oops with what the person should do.
    def damaged(file, backup)
      # Stop and tell. The earlier copy is one save behind: carrying on from it unasked could forget a letter that was
      # already sent and send it again. So nothing is changed here, and the person decides.
      said = 'Your record of what was sent cannot be read: ' + file.to_s + " is damaged. Nothing was changed and nothing was sent.\n"
      if backup.exist?
        raise Errors::Oops, said + 'A copy from one step earlier is next to it: ' + backup.to_s + '. To go back to it, keep the damaged file under another name, ' \
                            'then copy ' + backup.basename.to_s + ' to ' + file.basename.to_s + '. The copy may be missing your last step, so look at "status" before you send anything.'
      end
      raise Errors::Oops, said + 'There is no earlier copy. To start again, move that file somewhere else (keep it: it may still be readable by eye) and run "setup".'
    end

    def save(state)
      file = record_file('state.json')
      private_output(file) do |fresh|
        fresh.write(Util.to_json(state).b)
        fresh.flush
        if file.exist? # keep the state from one save earlier
          File.open(file, 'rb') do |previous|
            private_output(file.sub_ext('.bak')) { |backup| IO.copy_stream(previous, backup) }
          end
        end
      end
      Pages.refresh_pages(state)
    end

    LOCK_WAIT = 10 # seconds a run waits for another to finish before it says so and stops

    class << self
      attr_accessor :held, :lock_wait
    end
    self.held = 0

    # True when this run may go ahead, False when another run holds the lock. A system or a folder that has no such
    # locks (some network drives) is as it always was: the run goes ahead.
    def take(handle)
      handle.flock(File::LOCK_EX | File::LOCK_NB) != false
    rescue NotImplementedError, Errno::ENOLCK, Errno::EOPNOTSUPP
      true
    rescue Errno::EACCES, Errno::EAGAIN, Errno::EDEADLK
      false
    end

    # From reading the state to saving it, one run at a time. Two at once (a scheduled "auto" while you "send") would
    # each save what it read, and the later save would forget what the earlier one recorded: a letter that went out
    # would be a draft again, and would go out twice. The system holds the lock and lets go of it when the run ends,
    # however it ends, so a run that crashed never blocks the next.
    def one_at_a_time(wait: nil)
      return yield if held.positive? # this run already has it

      handle = begin
        File.open(record_file('state.lock'), 'a+')
      rescue SystemCallError # a folder that takes no new file: no lock, as before, and the save says what is wrong
        nil
      end
      begin
        limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + (wait.nil? ? (lock_wait || LOCK_WAIT) : wait)
        while handle && !take(handle)
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= limit
            raise Errors::Oops, 'Another run of this tool is still working (a scheduled "auto", or a window you left open in the middle of something). ' \
                                'Nothing was changed. Try again when it has finished.'
          end
          sleep 0.2
        end
        self.held += 1
        begin
          yield
        ensure
          self.held -= 1
        end
      ensure
        handle&.close # closing the file lets go of the lock
      end
    end

    def outbox(name)
      raise Errors::Oops, 'A draft or page must have a single filename inside the outbox.' unless name.match?(/\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,95}\.(?:eml|html)\z/)

      private_folder(home.join('outbox')).join(name)
    end
  end
end
