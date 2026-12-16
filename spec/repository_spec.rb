# frozen_string_literal: true

require 'open3'

# The repository itself: nothing personal or secret is ever committed.
RSpec.describe 'the repository' do
  root = File.expand_path('..', __dir__)

  define_method(:repository_files) do
    names = begin
      listed, _errors, status = Open3.capture3('git', 'ls-files', chdir: root)
      status.success? ? listed.lines.map(&:chomp).reject(&:empty?) : []
    rescue SystemCallError
      []
    end
    if names.empty? # not a git checkout: look at everything that is not obviously local
      names = Dir.glob('**/*', File::FNM_DOTMATCH, base: root).select { |name| File.file?(File.join(root, name)) }
                 .reject { |name| name.start_with?('.git/') || name.split('/').include?('vendor') || name.start_with?('.bundle/') }
    end
    names
  end

  it 'holds nothing personal or secret' do
    # Runs on every push. It knows nobody's name: it looks for the shapes that leaks take.
    names = repository_files
    expect(names).to include('fuck_data_brokers.rb')
    local_only = names.select do |name|
      %w[outbox .fuck_data_brokers].include?(name.split('/')[0]) || name.end_with?('state.json', '.eml', 'send.html', 'forms.html', 'update.txt', 'message.txt')
    end
    expect(local_only).to eq([]), "files that hold a real person's details are never committed"
    shapes = {
      "a path on someone's computer" => %r{[A-Za-z]:\\{1,2}Users\\{1,2}[^\\\s<]|/(?:home|Users)/(?!runner/)[a-z][a-z0-9_.-]+/|\bOneDrive\b|\bAppData\b},
      # a network block (10.0.0.0/8) names a range the tool refuses to visit, not anyone's machine
      'a private network address' => %r{\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b(?!/\d)},
      'a key or token' => /gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|sk-[A-Za-z0-9_-]{24,}|AKIA[0-9A-Z]{16}|xox[abpr]-[A-Za-z0-9-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----/,
      'a saved password' => /\b(?:FDB_SMTP_PASS|password|passwd|secret|api[_-]?key)\b\s*[:=]\s*["'][^"'\s]{8,}["']/i
    }
    allowed_mail = /@(?:[a-z0-9-]+\.)*example(?:\.(?:com|org|net))?\z|@users\.noreply\.github\.com\z/
    known_mail = %w[cai.communications@cai.gouv.qc.ca oaicintake@oaic.gov.au ppa@justice.gov.il contactenos@sic.gov.co someone@gmail.com avery@gmail.com avery@hotmail.com noreply@anthropic.com]
    found = []
    names.each do |name|
      next if name.end_with?('.png', '.jpg', '.ico', '.gif')

      text = File.binread(File.join(root, name)).force_encoding('UTF-8').scrub
      if name.start_with?('spec/') # the specs use an obvious fake password, and this spec holds the shapes themselves
        text = text.split("  it 'holds nothing personal or secret' do")[0].gsub('app-password-for-test', '')
      end
      shapes.each do |what, shape|
        text.scan(shape) { found << name + ': ' + what + ': ' + Regexp.last_match(0)[0, 40] }
      end
      next if %w[brokers.json more_brokers.json platforms.json].map { |list| 'lib/fuck_data_brokers/data/' + list }.include?(name) # the companies' own published privacy contacts

      text.scan(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/).uniq.each do |address|
        found << name + ': an email address that is not a made-up one: ' + address unless address.downcase.match?(allowed_mail) || known_mail.include?(address.downcase)
      end
      text.scan(/\(\d{3}\)\s?\d{3}[-. ]\d{4}|\b\d{3}[-.]\d{3}[-.]\d{4}\b/) { |phone| found << name + ': a phone number: ' + phone }
    end
    expect(found).to eq([])
  end

  it 'would catch a leak' do
    shapes = [/[A-Za-z]:\\{1,2}Users\\{1,2}[^\\\s<]/, /[A-Za-z]:\\{1,2}Users\\{1,2}[^\\\s<]/, %r{/(?:home|Users)/(?!runner/)[a-z][a-z0-9_.-]+/}, /gh[pousr]_[A-Za-z0-9]{30,}/, /\(\d{3}\)\s?\d{3}[-. ]\d{4}/]
    leaks = ['C:' + '\\' + 'Users' + '\\' + 'someone' + '\\' + 'file.txt', 'C:' + '\\\\' + 'Users' + '\\\\' + 'someone' + '\\\\' + 'file.txt', '/' + 'home' + '/someone/file', 'gh' + 'p_' + 'a' * 36, '(555) ' + '123-4567']
    shapes.zip(leaks).each { |shape, leak| expect(leak).to match(shape) }
    ['C:' + '\\' + 'Users' + '\\' + '<you>', 'C:' + '\\\\' + 'Users' + '\\\\' + '<you>'].each { |placeholder| expect(placeholder).not_to match(shapes[0]) }
  end
end
