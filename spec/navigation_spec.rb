# frozen_string_literal: true

require 'pty'

# Regression coverage for international keyboard input and menu selection.
RSpec.describe 'menu navigation' do
  it 'asks again for the jurisdiction, then accepts local digits' do
    allow(FDB::Prompts).to receive(:ask).and_return('²', '9' * 5000, '٠١')
    output_of { expect(FDB::Commands.pick_place('')).to eq(FDB::Laws::PLACES.keys.first) }
  end

  it 'rejects malformed numbers without running an action' do
    expect(FDB::Storage).not_to receive(:load)
    answers = ['²', '9' * 5000]
    allow(FDB::Prompts).to receive(:read_prompt) { answers.empty? ? raise(EOFError) : answers.shift }
    out = output_of { FDB::Menu.menu }
    expect(out.scan('Choose a listed number').size).to eq(2)
  end

  it 'offers the same quit confirmation for a local zero' do
    allow(FDB::Prompts).to receive(:read_prompt).and_return('٠')
    expect(FDB::Prompts).to receive(:confirm_quit).once.with(no_args).and_return(true)
    output_of { FDB::Menu.menu }
  end

  it 'shows on each page only the ways it can turn' do
    answers = %w[f f]
    allow(FDB::Prompts).to receive(:read_prompt) { answers.empty? ? raise(EOFError) : answers.shift }
    out = output_of { FDB::Menu.menu }
    first, rest = out.split('Get started')[1].split('Manage requests')
    middle, last = rest.split('More tools')
    expect(first).to include('F. Forward'), 'a new person must see that more options exist'
    expect(first).not_to include('B. Back')
    expect(middle).to include('B. Back')
    expect(middle).to include('F. Forward')
    expect(last).to include('B. Back')
    expect(last).not_to include('F. Forward')
  end

  it 'leaves nothing of the arrow keys in the answer on a real terminal', if: !Gem.win_platform? do
    PTY.open do |master, slave|
      slave.set_encoding('UTF-8')
      # Everything arrives at once, the way a fast typist or a terminal sends it: Left, Right, Up, Home (both forms).
      typist = Thread.new do
        sleep 0.3
        master.write("Zoë Examplx\x7feton\e[D\e[C\e[A\eOH\e[1;5D\r")
        master.flush
      end
      before_in, before_out = $stdin, $stdout
      terminal = StringIO.new
      terminal.define_singleton_method(:tty?) { true }
      begin
        $stdin, $stdout = slave, terminal
        expect(FDB::Prompts.read_prompt('Name: ')).to eq('Zoë Exampleton')
      ensure
        $stdin, $stdout = before_in, before_out
        typist.join
      end
    end
  end
end

RSpec.describe 'brokers by region' do
  it 'shows only the brokers whose records place them in the region' do
    region_state = { 'brokers' => {
      'more-eu' => { 'name' => 'Example Europe', 'only' => ['eu'] },
      'ca-example' => { 'name' => 'Example unspecified' },
      'app-demo' => { 'name' => 'Example platform', 'only' => ['eu'] },
      'dup' => { 'name' => 'Duplicate', 'only' => ['eu'], 'same_as' => 'more-eu' }
    } }
    allow(FDB::Roster).to receive(:load_brokers)
    [%w[3 Example\ Europe], %w[7 Example\ unspecified]].each do |choice, expected|
      allow(FDB::Prompts).to receive(:ask).and_return('9', choice)
      output = output_of { FDB::Commands.browse_brokers(region_state) }
      expect(output).to include('1. ' + expected)
      expect(output).not_to include('2. Example')
      expect(output).not_to include('Example platform')
      expect(output).not_to include('Duplicate')
    end
  end

  it 'puts every place with a law in a region' do
    placed = FDB::Commands::BROKER_REGIONS.values.flatten
    expect(FDB::Laws::PLACES.keys - placed).to eq(['other']), 'a new place needs a region, or its brokers land under Region unspecified'
  end

  it 'does not import when you go back' do
    allow(FDB::Prompts).to receive(:ask).and_return('0')
    expect(FDB::Roster).not_to receive(:load_brokers)
    output_of { FDB::Commands.browse_brokers({}) }
  end
end

# When your details change, a letter that goes by email because a form demanded ID keeps saying why.
RSpec.describe 'an ID wall letter written again' do
  it 'keeps saying it came by email because a form wanted ID' do
    person
    state['brokers']['me-both'] = { 'name' => 'Both Ways Broker', 'email' => 'privacy@both.example.com', 'website' => 'both.example.com', 'rights_url' => 'both.example.com/privacy', 'source' => 'added by you' }
    ref = FDB::Records.new_ref
    state['requests'][ref] = { 'ref' => ref, 'broker' => 'me-both', 'law' => 'ccpa', 'state' => 'draft', 'via' => 'form', 'subject' => 'x', 'body' => 'x', 'sent_at' => 0, 'due_at' => 0, 'answers' => [] }
    FDB::Tracker.form_demands_id(state, ref)
    FDB::Person.set_profile(state, 'Avery Exampleton', 'avery@example.com', 'Newtown', 'CA', 'USA', 'california')
    expect(FDB::Tracker.redraft(state)).to include(ref)
    body = state['requests'][ref]['body']
    expect(body).to include('Newtown')
    expect(body.scan(FDB::Templates::ID_WALL).size).to eq(1), 'the reason it came by email is kept, once'
    expect(body.index(FDB::Templates::ID_WALL)).to be < body.index('Reference ' + ref + '.')
  end
end
