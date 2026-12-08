# frozen_string_literal: true

require 'rails_helper'

# The end of a membership against the writers of a conversation, on two real
# connections with committed data.
#
# * Beside a reply: the removal locks the conversation (FOR NO KEY UPDATE), the
#   lock every write of a conversation takes first. A reply that holds it is
#   waited for; both commit, and the entry of the removal stands behind the
#   message.
# * Beside an add of the same person: the add reads the membership of the
#   newcomer without a lock, so a removal that commits meanwhile cannot see the
#   row the add is still writing. That row opens nothing while the person has
#   no membership, and the next membership ends it before it could.
# * Beside "+ Person" removing the same person from a conversation that holds a
#   pending invitation to their address: the removal holds the invitations
#   before any conversation, and their links only after the conversation, the
#   order of every other write; "+ Person" holds the conversation, then the
#   links. Neither waits for what the other holds, so both commit.
#
# A run is held inside its transaction until the example releases it; the
# other is watched in pg_stat_activity, never timed with a sleep.
RSpec.describe 'The end of a membership beside a write of a conversation', :ci_guard do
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
  let(:member_role) { create(:role, organisation: organisation) }
  let(:admin) { member(create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE)) }
  let(:creator) { member }
  let(:colleague) { member }
  let(:leaver) { member }

  def member(role = member_role)
    create(:user).tap { |user| create(:membership, user: user, organisation: organisation, role: role) }
  end

  def conversation_with(*people)
    create(:conversation, creator: people.first).tap do |created|
      people.each { |person| create(:conversation_participant, conversation: created, user: person) }
    end
  end

  def removal_of(user)
    RemoveMembershipService.new(membership: Membership.find_by!(user_id: user.id, organisation_id: organisation.id),
                                admin: User.find(admin.id))
  end

  def in_thread(name)
    Thread.new do
      Thread.current[:conversation_run] = name
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          result = yield
          raise "#{name} failed: #{result.inspect}" unless result == true || result.try(:success?)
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

  it 'waits for a reply that holds the conversation, and writes its entry behind the message' do
    conversation = conversation_with(creator, colleague, leaver)
    ready = Queue.new
    release = Queue.new
    hold(Notifications::ConversationNotifier, :call, :reply, ready, release)

    reply = in_thread(:reply) do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Gleich fertig.' },
                                      current_user: creator)
    end
    Timeout.timeout(10) { ready.pop }
    removal = in_thread(:remove) { removal_of(leaver).call }

    expect(waiting_query).to match(/\ASELECT "conversations"\.\S.* FROM "conversations" WHERE /)

    release << true
    [reply, removal].each { |thread| raise 'a run did not end' unless thread.join(20) }
    [reply, removal].each(&:value)

    posts = ConversationPost.where(conversation_id: conversation.id).in_order.pluck(:kind, :system_event)
    expect(posts).to eq([['message', nil], %w[system membership_ended]])
    expect(ConversationParticipant.where(conversation_id: conversation.id).pluck(:user_id))
      .to contain_exactly(creator.id, colleague.id)
    expect(Membership.where(user_id: leaver.id, organisation_id: organisation.id)).not_to exist
  ensure
    cancel_lock_waits
    release&.<< true
    [reply, removal].compact.each { |thread| thread.join(5) || thread.kill }
  end

  it 'lets "+ Person" remove the person while the removal holds their invitations, and both commit' do
    conversation = conversation_with(creator, admin, leaver)
    invitation = create(:invitation, organisation: organisation, email: leaver.email, conversation_only: true,
                                     sent_at: Time.current)
    create(:conversation_invitation, conversation: conversation, invitation: invitation, sent_at: Time.current)
    ready = Queue.new
    release = Queue.new
    # The removal is held where it turns from the invitations to the conversations.
    allow(ConversationParticipationRelease).to receive(:release).and_wrap_original do |original, **arguments|
      if Thread.current[:conversation_run] == :remove
        ready << true
        release.pop
      end
      original.call(**arguments)
    end

    removal = in_thread(:remove) { removal_of(leaver).call }
    Timeout.timeout(10) { ready.pop }
    removing = in_thread(:participant) do
      Actors::RemoveConversationParticipant.call(conversation: Conversation.find(conversation.id),
                                                 person: User.find(leaver.id), current_user: User.find(creator.id))
    end

    expect(removing.join(10)).to be_truthy, "\"+ Person\" waits on: #{waiting_query(timeout: 0).inspect}"
    removing.value
    release << true
    raise 'the removal did not end' unless removal.join(20)

    removal.value
    expect(ConversationParticipant.where(conversation_id: conversation.id).pluck(:user_id))
      .to contain_exactly(creator.id, admin.id)
    expect(ConversationPost.where(conversation_id: conversation.id, kind: 'system').pluck(:system_event))
      .to eq([Actors::RemoveConversationParticipant::SYSTEM_EVENT])
    expect(Invitation.where(id: invitation.id)).not_to exist
    expect(Membership.where(user_id: leaver.id, organisation_id: organisation.id)).not_to exist
  ensure
    cancel_lock_waits
    release&.<< true
    [removal, removing].compact.each { |thread| thread.join(5) || thread.kill }
  end

  # The admin adds: an account admin is offered every member (Conversations::Recipients).
  it 'leaves the row an add wrote meanwhile opening nothing, and the next membership ends it' do
    conversation = conversation_with(creator, admin)
    ready = Queue.new
    release = Queue.new
    hold(Conversations::ReadLeftRow, :call, :add, ready, release)

    add = in_thread(:add) do
      Actors::AddConversationParticipant.call(conversation: Conversation.find(conversation.id), person: leaver.id,
                                              current_user: admin)
    end
    Timeout.timeout(10) { ready.pop }
    removal = in_thread(:remove) { removal_of(leaver).call }
    raise 'the removal did not end beside the add' unless removal.join(20)

    removal.value
    release << true
    raise 'the add did not end' unless add.join(20)

    add.value

    # The row slipped through: it stands, and opens nothing without a membership.
    expect(ConversationParticipant.where(conversation_id: conversation.id, user_id: leaver.id)).to exist
    expect(Conversation.visible_to(User.find(leaver.id))).to be_empty

    create(:membership, user: User.find(leaver.id), organisation: organisation, role: member_role)

    expect(ConversationParticipant.where(conversation_id: conversation.id, user_id: leaver.id)).not_to exist
    expect(Conversation.visible_to(User.find(leaver.id))).to be_empty
    expect(ConversationPost.where(conversation_id: conversation.id, system_event: 'membership_ended')
                           .pluck(:user_id, :subject_user_id)).to eq([[leaver.id, leaver.id]])
  ensure
    cancel_lock_waits
    release&.<< true
    [add, removal].compact.each { |thread| thread.join(5) || thread.kill }
  end
end
