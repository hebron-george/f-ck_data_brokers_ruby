# frozen_string_literal: true

# The agent that animates on the first interactive launch.
RSpec.describe 'the first-launch agent' do
  def terminal
    StringIO.new.tap { |io| io.define_singleton_method(:tty?) { true } }
  end

  it 'shows the logo only on the first interactive launch' do
    ENV['NO_COLOR'] = '1'
    output = terminal
    before_in, before_out = $stdin, $stdout
    begin
      $stdin, $stdout = StringIO.new, output
      FDB::Intro.show_first_run_agent
      expect(Dir.children(folder)).to eq([])
      $stdin = terminal
      FDB::Intro.show_first_run_agent
      first = output.string.dup
      expect(first).to include("●")
      FDB::Intro.show_first_run_agent
      expect(output.string).to eq(first)
    ensure
      $stdin, $stdout = before_in, before_out
    end
  end

  it 'skips the animation on Ctrl+C and gives the cursor back' do
    ENV.delete('NO_COLOR')
    ENV.delete('TERM')
    ENV['WT_SESSION'] = 'test'
    output = terminal
    allow(FDB::Intro).to receive(:sleep).and_raise(Interrupt)
    allow(FDB::Prompts).to receive(:read_prompt).and_raise(EOFError)
    before_in, before_out = $stdin, $stdout
    begin
      $stdin, $stdout = terminal, output
      FDB::Menu.menu
    ensure
      $stdin, $stdout = before_in, before_out
    end
    intro, _, after = output.string.partition("\e[?25h")
    expect(intro).to include("\e[?25l"), 'the animation had started'
    expect(after).to include('Get started (1/3)'), 'the menu still comes after Ctrl+C'
    expect(File.exist?(File.join(folder, 'intro-seen'))).to be(true), 'a skipped intro counts as seen'
  end
end
