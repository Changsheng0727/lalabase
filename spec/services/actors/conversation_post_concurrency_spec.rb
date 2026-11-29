# frozen_string_literal: true

require 'rails_helper'

# Two posts into one conversation at the same time, on two real connections with
# committed data. Every write of a conversation takes the conversation row first
# (FOR NO KEY UPDATE), so the second post waits there, and then sees the row the
# first one wrote: one row per recipient, folded to two.
#
# The first post is held inside its transaction, right after the notifier wrote its
# rows, until the example releases it. The second post is watched in
# pg_stat_activity, never timed with a sleep. Without the conversation lock the
# second post would not find the first one's uncommitted row, would write a row of
# its own and fail on the unique index.
RSpec.describe Actors::PostToConversation, 'two posts at once', :ci_guard do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:first_author) { member }
  let(:second_author) { member }
  let(:reader) { member }
  let(:conversation) do
    create(:conversation, creator: first_author, title: 'Budget Nord GmbH').tap do |created|
      [first_author, second_author, reader].each do |user|
        create(:conversation_participant, conversation: created, user: user)
      end
    end
  end

  def member
    create(:user).tap do |user|
      create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    end
  end

  def post_in_thread(author, name, body)
    Thread.new do
      Thread.current[:conversation_run] = name
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          result = described_class.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                        current_user: author)
          raise "post #{name} failed: #{result.errors.inspect}" unless result.success?

          result.resource.id
        end
      end
    end
  end

  # Holds run :a after the notifier wrote its rows, inside the transaction of the
  # post, until `release` is fed.
  def hold_run_a(ready, release)
    allow(Notifications::ConversationNotifier).to receive(:call).and_wrap_original do |original, **arguments|
      answer = original.call(**arguments)
      if Thread.current[:conversation_run] == :a
        ready << true
        release.pop
      end
      answer
    end
  end

  # The query of the first other backend of this database that waits for a lock, or
  # nil when none waits before the deadline.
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

  # Ends the statement of every other backend of this database that waits for a lock,
  # so a wait that never ends fails its example instead of hanging the file.
  def cancel_lock_waits
    ActiveRecord::Base.connection.select_values(<<~SQL.squish)
      SELECT pg_cancel_backend(pid) FROM pg_stat_activity
      WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
    SQL
  end

  it 'lets the second post wait on the conversation row and fold into the same row' do
    conversation
    ready = Queue.new
    release = Queue.new
    hold_run_a(ready, release)

    first = post_in_thread(first_author, :a, 'Erster Stand.')
    Timeout.timeout(10) { ready.pop }
    second = post_in_thread(second_author, :b, 'Zweiter Stand.')

    query = waiting_query
    expect(query).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)
    expect(Notification.where(notifiable: conversation)).not_to exist

    release << true
    [first, second].each { |thread| raise 'a post did not end' unless thread.join(20) }
    first_id = first.value
    second_id = second.value

    reader_rows = Notification.where(notifiable: conversation, recipient_id: reader.id).to_a
    expect(reader_rows.size).to eq(1)
    expect(reader_rows.first).to have_attributes(group_count: 2, state: 'queued', actor_id: second_author.id)
    expect(reader_rows.first.payload).to eq('first_post_id' => first_id, 'last_post_id' => second_id,
                                            'post_ids' => [first_id, second_id],
                                            'actor_ids' => [first_author.id, second_author.id])
    expect(Notification.where(notifiable: conversation).group(:recipient_id).count)
      .to eq(reader.id => 1, second_author.id => 1, first_author.id => 1)
    expect(Conversation.find(conversation.id).last_post_at)
      .to eq(ConversationPost.visible_to(reader).find(second_id).created_at)
  ensure
    cancel_lock_waits
    release&.<< true
    [first, second].compact.each { |thread| thread.join(5) || thread.kill }
  end
end
