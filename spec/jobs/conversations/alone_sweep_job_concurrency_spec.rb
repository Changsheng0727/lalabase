# frozen_string_literal: true

require 'rails_helper'

# Two runs of Conversations::AloneSweepJob at once (the recurring schedule and a
# run by hand, or a run that outlasted its hour), on two real connections with
# committed data. Both read the same unmarked row; the first marks it under the
# lock of its conversation and the row, the second waits for that lock, asks
# the row again under it, finds the mark and sends nothing: one mail.
#
# The first run is held inside its transaction until the example releases it;
# the second is watched in pg_stat_activity, never timed with a sleep.
#
# The mark of a conversation nobody reads (frozen_at) is set and taken away under the
# same lock of the conversation row: a reader who posts meanwhile waits for it,
# and the post is written, whatever the mark says.
RSpec.describe Conversations::AloneSweepJob, 'twice at once', :ci_guard do
  self.use_transactional_tests = false

  let(:organisation) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:ada) { member }
  let(:ben) { member }
  let(:conversation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:conversation, organisation: organisation, creator: ada, title: 'Angebot').tap do |created|
        [ada, ben].each { |user| create(:conversation_participant, conversation: created, user: user) }
      end
    end
  end

  around { |example| with_test_queue_adapter { example.run } }

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    switch_conversations(on: false)
    Prosopite.pause
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def member
    create(:user).tap do |user|
      ActsAsTenant.with_tenant(organisation) do
        create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation), active: true)
      end
    end
  end

  def run_in_thread(name)
    Thread.new do
      Thread.current[:sweep_run] = name
      ActiveRecord::Base.connection_pool.with_connection { described_class.perform_now }
    end
  end

  def waiting_query(timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      query = ActiveRecord::Base.connection.select_value(<<~SQL.squish)
        SELECT query FROM pg_stat_activity
        WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
        LIMIT 1
      SQL
      return query if query
      return nil if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.02
    end
  end

  def cancel_lock_waits
    ActiveRecord::Base.connection.select_values(<<~SQL.squish)
      SELECT pg_cancel_backend(pid) FROM pg_stat_activity
      WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
    SQL
  end

  it 'marks the row once and sends one mail' do
    conversation
    Membership.where(user_id: ben.id, organisation_id: organisation.id).update_all(active: false)
    ready = Queue.new
    release = Queue.new
    sent = Queue.new
    allow(ConversationAloneSpells).to receive(:mark!).and_wrap_original do |original, *arguments, **options|
      answer = original.call(*arguments, **options)
      if Thread.current[:sweep_run] == :first
        ready << true
        release.pop
      end
      answer
    end
    allow(ConversationMailer).to receive(:with).and_wrap_original do |original, **params|
      sent << params[:user].id
      original.call(**params)
    end

    first = run_in_thread(:first)
    Timeout.timeout(10) { ready.pop }
    second = run_in_thread(:second)

    expect(waiting_query).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    [first, second].each { |thread| raise 'a run did not end' unless thread.join(20) }
    [first, second].each(&:value)

    expect(sent.size).to eq(1)
    expect(sent.pop).to eq(ada.id)
    marked = ActsAsTenant.without_tenant { ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: ada.id) }
    expect(marked.alone_notified_at).to be_present
  ensure
    cancel_lock_waits
    release&.<< true
    [first, second].compact.each { |thread| thread.join(5) || thread.kill }
  end

  it 'holds the lock of the conversation row while it marks, and a post meanwhile waits and is written' do
    conversation
    Membership.where(organisation_id: organisation.id).update_all(active: false)
    allow(Conversations::LiveSignal).to receive(:call)
    ready = Queue.new
    release = Queue.new
    allow(ConversationFrozenMarks).to receive(:mark!).and_wrap_original do |original, *arguments, **options|
      answer = original.call(*arguments, **options)
      ready << answer
      release.pop
      answer
    end

    sweep = run_in_thread(:first)
    expect(Timeout.timeout(10) { ready.pop }).to be(true)
    Membership.where(organisation_id: organisation.id).update_all(active: true)
    poster = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                          params: { body: 'Wieder da.' }, current_user: User.find(ada.id))
        end
      end
    end

    expect(waiting_query).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    [sweep, poster].each { |thread| raise 'a thread did not end' unless thread.join(20) }
    sweep.value
    expect(poster.value).to be_success

    stored = ActsAsTenant.without_tenant { Conversation.find(conversation.id) }
    expect(stored.frozen_at).to be_present
    texts = ActsAsTenant.with_tenant(organisation) { stored.conversation_posts.map { |post| post.content.to_plain_text } }
    expect(texts).to eq(['Wieder da.'])
  ensure
    cancel_lock_waits
    release&.<< true
    [sweep, poster].compact.each { |thread| thread.join(5) || thread.kill }
  end

  it 'holds the lock of the conversation row while it takes the mark away, and a post meanwhile waits and is written' do
    conversation
    ActsAsTenant.without_tenant { Conversation.where(id: conversation.id).update_all(frozen_at: 1.day.ago) }
    allow(Conversations::LiveSignal).to receive(:call)
    ready = Queue.new
    release = Queue.new
    allow(ConversationFrozenMarks).to receive(:clear!).and_wrap_original do |original, *arguments|
      answer = original.call(*arguments)
      ready << answer
      release.pop
      answer
    end

    sweep = run_in_thread(:first)
    expect(Timeout.timeout(10) { ready.pop }).to be(true)
    poster = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                          params: { body: 'Wieder da.' }, current_user: User.find(ada.id))
        end
      end
    end

    expect(waiting_query).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    [sweep, poster].each { |thread| raise 'a thread did not end' unless thread.join(20) }
    sweep.value
    expect(poster.value).to be_success

    stored = ActsAsTenant.without_tenant { Conversation.find(conversation.id) }
    expect(stored.frozen_at).to be_nil
    texts = ActsAsTenant.with_tenant(organisation) { stored.conversation_posts.map { |post| post.content.to_plain_text } }
    expect(texts).to eq(['Wieder da.'])
  ensure
    cancel_lock_waits
    release&.<< true
    [sweep, poster].compact.each { |thread| thread.join(5) || thread.kill }
  end
end
