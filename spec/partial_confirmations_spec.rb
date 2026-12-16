# frozen_string_literal: true

# A confirmation that names only some of the addresses a broker was given: one follow-up, naming only the others.
RSpec.describe 'a confirmation that names only some addresses' do
  first, second, third = 'avery.exampleton@example.com', 'avery@work.example', 'a.e@example.org'
  writing_from = 'requests@privacy.example'
  # Real replies, with the names and addresses taken out. A broker's confirmation page, opened from its link:
  page = "Request confirmed\nThank you. Your data removal request for a**************n@example.com is confirmed. We will not sell or share " \
         'the information we hold under that address, and we will delete it no later than one month after the day we received your request.'
  # The same broker's email a few minutes later, which names only the address the letter came from, and says the rest is covered:
  email = "Hello,\nWe have received your request to remove your information from our database, and we are acting on it. Thank you for " \
          "confirming it. There is nothing more you need to do.\nWe will delete the information we hold under your email address, " +
          writing_from + ". We will complete your request no later than one month after the day we received it.\nEverything in this " \
                         'letter applies in the same way to the other email addresses you named in your message.'
  # A broker that names only the first address, though it may have deleted everything:
  first_only = 'Your information has been deleted from our systems. The records held under ' + first + ' were removed on 2 December.'

  let(:request) do
    FDB::Person.set_profile(state, 'Avery Exampleton', writing_from, 'Sampleville', 'CA', 'USA', 'california', [first, second, third].join(', '), true)
    FDB::Roster.import_registry(state, FdbSupport::REGISTRY)
    ref = FDB::Tracker.prepare(state, 1)[0]['ref']
    FDB::Tracker.mark_sent(state, [ref])
    state['requests'][ref]
  end

  before { request }

  it 'finds addresses written out or masked' do
    expect(FDB::Replies.names_address('records under Avery.Exampleton@Example.com.', first)).to be(true)
    expect(FDB::Replies.names_address(page, first)).to be(true)
    expect(FDB::Replies.names_address(page, third)).to be(false) # same first and last letter is not enough on another domain
    expect(FDB::Replies.names_address('write to xavery@work.example', second)).to be(false)
  end

  it 'asks once about the others when only the first address is named' do
    result = FDB::Replies.read_reply(state, request['ref'], first_only)
    expect([result['kind'], request['state']]).to eq(%w[done answered])
    body = result['answer']['body']
    expect(body).to include(second)
    expect(body).to include(third)
    expect(body).not_to include(first) # only the addresses the reply left out
    expect(body).not_to include(writing_from)
    expect(state['mail'].map { |item| item['label'] }).to eq(['answer-partial'])
    # Their next "done", after the follow-up went, closes it: one follow-up, never a loop.
    FDB::Records.clear_mail(state, ->(item) { item['ref'] == request['ref'] })
    again = FDB::Replies.read_reply(state, request['ref'], first_only)
    expect([again['answer'], request['state']]).to eq([nil, 'done'])
  end

  it 'reads a masked address on a confirmation page' do
    result = FDB::Replies.read_reply(state, request['ref'], page)
    expect(result['kind']).to eq('received')
    expect(result['answer']).to be_nil
    result = FDB::Replies.read_reply(state, request['ref'], 'Your information for a****n@example.com has been deleted from our systems.')
    expect(result['answer']['kind']).to eq('partial')
    expect(result['answer']['body']).to include(second + ' and ' + third)
  end

  it 'writes no follow-up when every address is covered or none is named' do
    [email, 'Your information has been deleted from our systems.', 'We have deleted the records held under ' + first + ', ' + second + ' and ' + third + '.'].each do |text|
      request.merge!('state' => 'sent', 'answers' => [])
      result = FDB::Replies.read_reply(state, request['ref'], text)
      expect(result['answer']).to be_nil, text
    end
    expect(FDB::Records.unsent(state)).to eq([])
  end

  it 'never calls one address given partial' do
    profile = state['profile'].merge('email2' => first)
    expect(FDB::Replies.left_out(profile, first_only, request['body'])).to eq([])
  end

  it 'does not take a receipt as confirming any address' do
    reply = 'We have received your privacy request from ' + first + '. Your ticket number is 48213.'
    result = FDB::Replies.read_reply(state, request['ref'], reply)
    expect([result['answer'], request['state']]).to eq([nil, 'acknowledged'])
    expect(FDB::Records.unsent(state)).to eq([])
  end

  it 'cannot close the request with a quoted follow-up' do
    ref = request['ref']
    result = FDB::Replies.read_reply(state, ref, 'We hold no record of you. We checked ' + first + '.')
    expect(result['kind']).to eq('no_record')
    FDB::Tracker.mark_sent(state, [ref])
    reply = "Thank you, we are looking into this.\n> " + result['answer']['body'].gsub("\n", "\n> ")
    expect(FDB::Replies.read_reply(state, ref, reply)['answer']).to be_nil
    expect(request['state']).to eq('answered')
  end

  it 'never sends a new address to an old broker' do
    state['profile']['email2'] = first + ', new@example.org'
    expect(FDB::Replies.read_reply(state, request['ref'], first_only)['answer']).to be_nil
    expect(FDB::Records.unsent(state)).to eq([])
    expect(FDB::Replies.names_address(first + '.invalid', first)).to be(false)
  end
end
