#!/usr/bin/env ruby
# frozen_string_literal: true

# Run f*ck_data_brokers straight from a download of this repository:
#
#     ruby fuck_data_brokers.rb          the menu
#     ruby fuck_data_brokers.rb --help   every command
#
# Installed as a gem, the same thing is the command `fuck-data-brokers`. The code lives in lib/fuck_data_brokers;
# this file only points Ruby at it, so commands, MCP settings and schedules that name this file keep working.

source = File.join(__dir__, 'lib')

if File.file?(File.join(source, 'fuck_data_brokers', 'cli.rb'))
  $LOAD_PATH.unshift(source)
end

begin
  require 'fuck_data_brokers'
rescue LoadError
  abort "The lib folder that holds the tool is not next to this file, and no installed copy was found.\n" \
        "Download the whole repository (the green Code button, then Download ZIP),\n" \
        'or install it with:  gem install fuck_data_brokers'
end

exit(FuckDataBrokers.main(ARGV) || 0) if $PROGRAM_NAME == __FILE__
