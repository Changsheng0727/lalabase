# frozen_string_literal: true

require 'rails_helper'

# A removal from a conversation against the acceptance of an invitation the
# removed person still had for it, on two real connections with committed data.
#
# The removal takes the conversation off the invitation under the lock of the
# conversation row (Conversations::EndParticipation). The acceptance waits for
# that lock in the statement that reads the conversations of the invitation, and
# that statement still reads the link as it stood before the removal. Asked again
# under the lock (Conversations::JoinByInvitation#still_sent?), the link is gone:
# the person joins the other conversation of the invitation and not this one.
#
# The removal is held inside its transaction until the example releases it; the
# acceptance is watched in pg_stat_activity, never timed with a sleep.
RSpec.describe Actors::RemoveConversationParticipant, 'against an acceptance', :ci_guard do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:creator) { member }
  let(:leaver) { member }
  let(:conversation) { conversation_with(creator, leaver) }
  let(:other) { conversation_with(creator) }

  def member
    create(:user).tap do |user|
      create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    end
  end

  def conversation_with(*people)
    create(:conversation, creator: people.first).tap do |created|
      people.each { |person| create(:conversation_participant, conversation: created, user: person) }
    end
  end

  def invitation_for(*conversations)
    create(:invitation, organisation: organisation, email: leaver.email, inviter: creator,
                        role: Role.guest_for(organisation), conversation_only: true, sent_at: 1.hour.ago).tap do |sent|
      conversations.each do |each|
        create(:conversation_invitation, invitation: sent, conversation: each, added_by: creator)
      end
    end
  end

  def in_thread(name)
    Thread.new do
      Thread.current[:conversation_run] = name
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          result = yield
          raise "#{name} failed: #{result.errors.inspect}" unless result.success?
        end
      end
    end
  end

  # Holds the run named `name` after `method` of `target` returned, inside its
  # transaction, until `release` is fed.
  def hold(target, method, name, ready, release)
    allow(target).to receive(method).and_wrap_original do |original, **arguments, &block|
      answer = original.call(**arguments, &block)
      if Thread.current[:conversation_run] == name
        ready << true
        release.pop
      end
      answer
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

  it 'lets the acceptance that waited for the removal join the other conversation, and not this one' do
    invitation = invitation_for(conversation, other)
    ready = Queue.new
    release = Queue.new
    hold(Conversations::EndParticipation, :call, :remove, ready, release)

    removal = in_thread(:remove) do
      described_class.call(conversation: Conversation.find(conversation.id), person: leaver, current_user: creator)
    end
    Timeout.timeout(10) { ready.pop }
    acceptance = in_thread(:accept) do
      Actors::AcceptInvitation.new(invitation: Invitation.find(invitation.id), current_user: leaver).call
    end

    # The statement that reads the conversations of the invitation (its text
    # is cut short there: the columns of both tables come first).
    expect(waiting_query).to match(/\ASELECT "conversation_invitations"\./)

    release << true
    [removal, acceptance].each { |thread| raise 'a run did not end' unless thread.join(20) }
    [removal, acceptance].each(&:value)

    expect(Conversation.visible_to(leaver).pluck(:id)).to eq([other.id])
    expect(ConversationPost.where(subject_user_id: leaver.id, system_event: 'invitation_accepted')
                           .pluck(:conversation_id)).to eq([other.id])
  ensure
    cancel_lock_waits
    release&.<< true
    [removal, acceptance].compact.each { |thread| thread.join(5) || thread.kill }
  end
end
