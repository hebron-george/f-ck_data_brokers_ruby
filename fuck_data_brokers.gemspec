# frozen_string_literal: true

require_relative 'lib/fuck_data_brokers/version'

Gem::Specification.new do |spec|
  spec.name = 'fuck_data_brokers'
  spec.version = FuckDataBrokers::VERSION
  spec.authors = ['The fuck_data_brokers contributors']
  spec.summary = 'Make data brokers delete you: legal deletion letters, form help, reply reading and chasing.'
  spec.description = 'Writes legal deletion and opt-out letters to registered data brokers, sends them from your own mailbox, ' \
                     'reads their replies, answers their excuses and chases the ones that go quiet. Includes an MCP server.'
  spec.license = 'MIT'
  spec.homepage = 'https://databrokers.dev/'
  spec.required_ruby_version = '>= 3.2'
  spec.metadata = { 'source_code_uri' => 'https://github.com/hebron-george/f-ck_data_brokers_ruby', 'rubygems_mfa_required' => 'true' }

  spec.files = Dir['lib/**/*.rb', 'lib/fuck_data_brokers/data/*.json', 'exe/*', 'LICENSE', 'README.md', 'policy.md', 'SECURITY.md']
  spec.bindir = 'exe'
  spec.executables = ['fuck-data-brokers']
  spec.require_paths = ['lib']

  # Bundled with Ruby, but outside the default gems since Ruby 3.4.
  spec.add_dependency 'net-imap'
  spec.add_dependency 'net-smtp'
end
