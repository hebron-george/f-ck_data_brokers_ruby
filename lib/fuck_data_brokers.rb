# frozen_string_literal: true

# f*ck_data_brokers
#
# Data brokers collect your name, address and habits without asking, sell them to
# strangers, and then act confused when you object. This tool makes them delete you.
#
# No dependencies beyond Ruby itself. Everything stays on your computer.
#
#     fuck-data-brokers          manual mode: a menu, no AI needed
#     fuck-data-brokers mcp      start the built-in MCP server locally over stdin and stdout
#     fuck-data-brokers auto     the whole routine in one go; schedule it
#     fuck-data-brokers --help   every command
#
# From a download of the repository, `ruby fuck_data_brokers.rb` runs the same thing.
#
# What it does:
#   1. Gets the list of registered data brokers from official public registries.
#   2. Writes each one a proper legal deletion and opt-out letter, in your name.
#   3. When a broker insists on its web form, gives you the form and what to paste.
#   4. Reads their replies and tells you what the excuse means and what to answer.
#   5. Chases the ones that go quiet, and tells you where to complain.
#
# What it never does: send your ID, send your street address, click their links,
# get past a CAPTCHA for you, or believe a broker that says "we value your privacy".
#
# How the code is laid out, from the bottom up:
#   errors, clock, laws, addresses    plain building blocks
#   storage, person, templates        your state file, your details, the letter text
#   registry                          the broker list, from registries and reviewed reports
#   outbound, records, pages          sending, each request's record, the send and forms pages
#   formcheck, roster, replies        reading forms, your copy of the list, reading replies
#   inbound, tracker                  reading your mailbox, each request from draft to done
#   mcp_server, commands, menu, cli   the ways in: an AI, a menu, the command line
#   prompts, intro                    the console, and the agent on first launch

require_relative 'fuck_data_brokers/version'
require_relative 'fuck_data_brokers/util'
require_relative 'fuck_data_brokers/errors'
require_relative 'fuck_data_brokers/clock'
require_relative 'fuck_data_brokers/laws'
require_relative 'fuck_data_brokers/addresses'
require_relative 'fuck_data_brokers/mime'
require_relative 'fuck_data_brokers/html'
require_relative 'fuck_data_brokers/storage'
require_relative 'fuck_data_brokers/vault'
require_relative 'fuck_data_brokers/prompts'
require_relative 'fuck_data_brokers/person'
require_relative 'fuck_data_brokers/templates'
require_relative 'fuck_data_brokers/registry'
require_relative 'fuck_data_brokers/mailsettings'
require_relative 'fuck_data_brokers/outbound'
require_relative 'fuck_data_brokers/records'
require_relative 'fuck_data_brokers/pages'
require_relative 'fuck_data_brokers/formcheck'
require_relative 'fuck_data_brokers/roster'
require_relative 'fuck_data_brokers/replies'
require_relative 'fuck_data_brokers/mailapi'
require_relative 'fuck_data_brokers/gmail'
require_relative 'fuck_data_brokers/cloudmail'
require_relative 'fuck_data_brokers/simplelogin'
require_relative 'fuck_data_brokers/inbound'
require_relative 'fuck_data_brokers/tracker'
require_relative 'fuck_data_brokers/intro'
require_relative 'fuck_data_brokers/mcp_server'
require_relative 'fuck_data_brokers/commands'
require_relative 'fuck_data_brokers/menu'
require_relative 'fuck_data_brokers/cli'

module FuckDataBrokers
  # The command line, for scripts that name the library rather than the executable.
  def self.main(argv = nil)
    CLI.main(argv)
  end
end
