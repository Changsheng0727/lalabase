# frozen_string_literal: true

require 'rails_helper'

# What:  POST /api/v1/organisations/:organisation_id/conversations sent twice at the
#        same moment with one Idempotency-Key, over two connections with real
#        commits: one conversation is started, and the second request answers what
#        the first one answered.
# Why:   the store of the keys writes first and remembers then
#        (Mcp::IdempotencyStore), so two requests that arrive together both find no
#        stored answer. A client that retries after a timeout while its first request
#        still runs would start the conversation twice, and the recipients would get
#        it twice. The controller therefore lets requests of one token with one key
#        run one after the other (ConversationsController#one_start_per_key).
RSpec.describe 'POST /api/v1/organisations/:organisation_id/conversations sent twice at once', :ci_guard, type: :request do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
  end

  include_context 'with conversations over a token'

  after { Prosopite.resume }

  let(:entered) { Queue.new }
  let(:release) { Queue.new }
  let(:calls) { Concurrent::AtomicFixnum.new }

  # The first request that reaches the writer stays in front of it until the
  # example lets it go; every later one passes. Installed once the test data
  # stand, so nothing of the world goes through it.
  def hold_the_first_request
    allow(Actors::StartConversation).to receive(:call).and_wrap_original do |original, **arguments|
      first = calls.increment == 1
      entered << true
      release.pop if first
      original.call(**arguments)
    end
  end

  # One request on a session and a connection of its own. => [status, body]
  def send_in_thread(pat, key, body)
    path = "/api/v1/organisations/#{north.id}/conversations"
    headers = json_headers(pat, 'Idempotency-Key' => key)
    payload = { recipient_ids: [author.id], body: body }.to_json
    Thread.new do
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.post(path, params: payload, headers: headers)
      [session.response.status, session.response.parsed_body]
    end
  end

  # Requests of this database that wait for a lock of a key.
  def waiting_for_a_key
    ApplicationRecord.connection.select_value(<<~SQL.squish).to_i
      SELECT count(*) FROM pg_locks
      WHERE locktype = 'advisory' AND NOT granted
        AND database = (SELECT oid FROM pg_database WHERE datname = current_database())
    SQL
  end

  def wait_until(seconds: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until yield
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.05
    end
    true
  end

  def first_messages
    ActsAsTenant.with_tenant(north) do
      ConversationPost.where(conversation_id: Conversation.where(organisation_id: north.id).select(:id))
                      .order(:created_at, :id).map { |post| post.plain_text_version.to_s.strip }
    end
  end

  def finish(*workers)
    3.times { release << true }
    workers.compact.each { |worker| worker.join(15) || worker.kill }
  end

  it 'starts one conversation: the second request waits for the first and answers what it answered' do
    pat = token_for
    hold_the_first_request
    first = send_in_thread(pat, 'start-key-0001', 'Nur einmal.')
    Timeout.timeout(10) { entered.pop }
    second = send_in_thread(pat, 'start-key-0001', 'Nur einmal.')
    waited = wait_until { waiting_for_a_key == 1 }
    release << true
    answers = [first, second].map { |worker| worker.join(15)&.value }

    expect(first_messages).to eq(['Nur einmal.'])
    expect(waited).to be(true)
    expect(calls.value).to eq(1)
    expect(answers.map(&:first)).to eq([201, 201])
    expect(answers.second.last).to eq(answers.first.last)
  ensure
    finish(first, second)
  end

  it 'lets a request with another key through while the first one still runs (the counterpart)' do
    pat = token_for
    hold_the_first_request
    first = send_in_thread(pat, 'start-key-0002', 'Die eine.')
    Timeout.timeout(10) { entered.pop }
    second = send_in_thread(pat, 'other-key-0003', 'Die andere.')
    answer = second.join(15)&.value

    expect(answer&.first).to eq(201)
    expect(first).to be_alive
    expect(first_messages).to eq(['Die andere.'])

    release << true
    expect(first.join(15)&.value&.first).to eq(201)
    expect(first_messages).to eq(['Die andere.', 'Die eine.'])
  ensure
    finish(first, second)
  end
end
