# frozen_string_literal: true

require 'rails_helper'

# The delete of a conversation beside the other writes that take its row, on two
# real connections with committed data.
#
# The delete holds the conversation row (FOR NO KEY UPDATE) and keeps it,
# deleted, until it commits. A write that waited for the row finds it gone:
# * a post raises the RecordNotFound of its lock (re-raised outside production)
#   and writes nothing;
# * a second delete is refused like a conversation that does not exist;
# * the end of a membership leaves the deleted conversation out and ends the
#   person's other participations;
# * an acceptance joins the conversations of its invitation that still stand.
# The other way round, the delete waits for the end of a membership and for an
# acceptance, and takes what they wrote into the conversation.
#
# The delete holds the notification rows about the conversation before it
# deletes those without a mail log: a log written meanwhile is waited for, and
# its row stays.
#
# A run is held inside its transaction until the example releases it; the other
# is watched in pg_stat_activity by the pid of its backend, never timed with a
# sleep.
RSpec.describe Actors::DestroyConversation, 'beside other writes', :ci_guard do
  self.use_transactional_tests = false

  around { |example| with_test_queue_adapter { example.run } }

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

  def member(role = member_role)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role)
    User.find(user.id)
  end

  def conversation_with(*people, title: 'Angebot')
    create(:conversation, creator: people.first, title: title).tap do |created|
      people.each { |person| create(:conversation_participant, conversation: created, user: person) }
    end
  end

  def write(conversation, by:, body: 'Das Angebot steht.')
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                             current_user: User.find(by.id))
    raise "the message was not written: #{result.errors.inspect}" unless result.success?

    result.resource
  end

  # A row as the notifier (in_app) or the mail job (email) writes it: no project, ids only.
  def row_about(conversation, recipient, channel:)
    Notification.create!(
      organisation: organisation, recipient: recipient, actor: creator, notifiable: conversation, project: nil,
      event_type: 'conversation_posted', channel: channel, priority: 'normal', score: 30, state: 'queued',
      group_count: 1, first_event_at: Time.current, happened_at: Time.current, last_event_at: Time.current,
      payload: { 'actor_ids' => [creator.id] }, group_key: "conversation:#{conversation.id}",
      dedupe_fingerprint: SecureRandom.hex(16)
    )
  end

  def delete(conversation, as:)
    described_class.call(conversation: Conversation.find(conversation.id), current_user: User.find(as.id))
  end

  def removal_of(user)
    RemoveMembershipService.new(membership: Membership.find_by!(user_id: user.id, organisation_id: organisation.id),
                                admin: User.find(admin.id))
  end

  def remove(user)
    service = removal_of(user)
    raise "the removal failed: #{service.errors.inspect}" unless service.call == true

    true
  end

  def accept(invitation, as:)
    Actors::AcceptInvitation.new(invitation: Invitation.find(invitation.id), current_user: User.find(as.id)).call
  end

  # A guest invitation (conversation only) of `email`, sent for each of `conversations`.
  def invitation_for(email, *conversations)
    create(:invitation, organisation: organisation, email: email, inviter: creator,
                        role: Role.guest_for(organisation), conversation_only: true, sent_at: 1.hour.ago).tap do |sent|
      conversations.each do |each|
        create(:conversation_invitation, invitation: sent, conversation: each, added_by: creator)
      end
    end
  end

  # Runs the block as the run `name` on a connection of its own, under the
  # tenant. Answers the thread (its value is the block's) and the pid of its
  # backend.
  def in_thread(name, &block)
    pid = Queue.new
    thread = Thread.new do
      Thread.current[:conversation_run] = name
      Thread.current.report_on_exception = false
      ActiveRecord::Base.connection_pool.with_connection do
        pid << backend_pid
        ActsAsTenant.with_tenant(organisation, &block)
      end
    end
    [thread, Timeout.timeout(10) { pid.pop }]
  end

  # Holds the run named `name` after `method` of `target` returned, inside its
  # transaction, until `release` is fed.
  def hold(target, method, name, ready, release)
    allow(target).to receive(method).and_wrap_original do |original, *arguments, **options, &block|
      answer = original.call(*arguments, **options, &block)
      if Thread.current[:conversation_run] == name
        ready << true
        release.pop
      end
      answer
    end
  end

  # The delete, held right after the conversation's destroy ran (its last
  # step), with the row deleted and locked, until the transaction is released.
  def hold_delete(ready, release)
    hold(Invitation, :delete_left_by_conversations!, :delete, ready, release)
  end

  # The statement the backend `pid` waits in for a lock, or nil when it did not
  # wait within 10 seconds.
  def waiting_statement(pid)
    return unless waiting_for_lock?(pid)

    ActiveRecord::Base.connection.select_value(
      ActiveRecord::Base.sanitize_sql_array(['SELECT query FROM pg_stat_activity WHERE pid = ?', pid])
    )
  end

  # Ends the statement of each of `pids` that still waits for a lock, so a wait
  # that never ends fails its example instead of hanging the file.
  def cancel_lock_waits(*pids)
    pids = pids.compact
    return if pids.empty?

    ActiveRecord::Base.connection.select_values(
      ActiveRecord::Base.sanitize_sql_array(
        ["SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE pid IN (?) AND wait_event_type = 'Lock'", pids]
      )
    )
  end

  # Whether the thread ended within `within` seconds. Thread#join raises what
  # the thread ended with; that is read by the example through #value.
  def ended?(thread, within:)
    thread.join(within)
    !thread.alive?
  rescue StandardError
    true
  end

  def finish(*threads)
    threads.each { |thread| raise 'a run did not end' unless ended?(thread, within: 20) }
  end

  def stop(threads, pids, release)
    cancel_lock_waits(*pids)
    release&.<< true
    threads.compact.each { |thread| ended?(thread, within: 5) || thread.kill }
  end

  def rows_of(conversation)
    { posts: ConversationPost.where(conversation_id: conversation.id).count,
      participants: ConversationParticipant.where(conversation_id: conversation.id).count,
      notifications: Notification.where(notifiable_type: 'Conversation', notifiable_id: conversation.id).count }
  end

  it 'answers a post that waited for the delete with the RecordNotFound of its lock, and leaves nothing' do
    conversation = conversation_with(creator, colleague)
    earlier = write(conversation, by: creator)
    expect(rows_of(conversation)).to eq(posts: 1, participants: 2, notifications: 1)
    expect(ActionText::RichText.where(record_type: 'ConversationPost', record_id: earlier.id)).to exist
    ready = Queue.new
    release = Queue.new
    hold_delete(ready, release)

    deleting, = in_thread(:delete) { delete(conversation, as: creator) }
    Timeout.timeout(10) { ready.pop }
    posting, posting_pid = in_thread(:post) do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Noch da?' },
                                      current_user: User.find(colleague.id))
    end

    expect(waiting_statement(posting_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    finish(deleting, posting)
    expect(deleting.value).to be_success
    expect { posting.value }.to raise_error(ActiveRecord::RecordNotFound)

    expect(Conversation.where(id: conversation.id)).not_to exist
    expect(rows_of(conversation)).to eq(posts: 0, participants: 0, notifications: 0)
    # The rich text of the earlier message went with it, and the post that waited wrote none.
    expect(ActionText::RichText.where(record_type: 'ConversationPost')).not_to exist
  ensure
    stop([deleting, posting], [posting_pid], release)
  end

  it 'refuses the second of two deletes at once like a conversation that does not exist' do
    conversation = conversation_with(creator, colleague)
    ready = Queue.new
    release = Queue.new
    hold_delete(ready, release)

    first, = in_thread(:delete) { delete(conversation, as: creator) }
    Timeout.timeout(10) { ready.pop }
    second, second_pid = in_thread(:second_delete) { delete(conversation, as: creator) }

    expect(waiting_statement(second_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    finish(first, second)
    expect(first.value).to be_success
    expect(second.value).not_to be_success
    expect(second.value.code).to eq(:forbidden)
    expect(Conversation.where(id: conversation.id)).not_to exist
    expect(rows_of(conversation)).to eq(posts: 0, participants: 0, notifications: 0)
  ensure
    stop([first, second], [second_pid], release)
  end

  describe 'the end of a membership' do
    let(:leaver) { member }
    let(:doomed) { conversation_with(creator, leaver) }
    let(:other) { conversation_with(creator, leaver, title: 'Rechnung') }

    before { [admin, doomed, other] }

    def expect_ended_beside_the_delete
      expect(Conversation.where(id: doomed.id)).not_to exist
      expect(rows_of(doomed)).to eq(posts: 0, participants: 0, notifications: 0)
      expect(ConversationParticipant.where(conversation_id: other.id).pluck(:user_id)).to eq([creator.id])
      expect(ConversationPost.where(conversation_id: other.id, system_event: ConversationParticipationRelease::SYSTEM_EVENT)
                             .pluck(:user_id, :subject_user_id)).to eq([[leaver.id, leaver.id]])
      expect(Membership.where(user_id: leaver.id, organisation_id: organisation.id)).not_to exist
    end

    it 'leaves out the conversation a delete took while the removal waited, and ends the other participation' do
      ready = Queue.new
      release = Queue.new
      hold_delete(ready, release)

      deleting, = in_thread(:delete) { delete(doomed, as: creator) }
      Timeout.timeout(10) { ready.pop }
      removing, removing_pid = in_thread(:remove) { remove(leaver) }

      expect(waiting_statement(removing_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

      release << true
      finish(deleting, removing)
      expect(deleting.value).to be_success
      expect(removing.value).to be(true)
      expect_ended_beside_the_delete
    ensure
      stop([deleting, removing], [removing_pid], release)
    end

    it 'lets the delete wait for the removal, and takes the entry the removal wrote into the conversation' do
      ready = Queue.new
      release = Queue.new
      hold(ConversationParticipationRelease, :release, :remove, ready, release)

      removing, = in_thread(:remove) { remove(leaver) }
      Timeout.timeout(10) { ready.pop }
      deleting, deleting_pid = in_thread(:delete) { delete(doomed, as: creator) }

      expect(waiting_statement(deleting_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

      release << true
      finish(removing, deleting)
      expect(removing.value).to be(true)
      expect(deleting.value).to be_success
      expect_ended_beside_the_delete
    ensure
      stop([removing, deleting], [deleting_pid], release)
    end
  end

  describe 'an acceptance' do
    let(:guest) { create(:user) }
    let(:doomed) { conversation_with(creator, colleague) }
    let(:second) { conversation_with(creator, colleague, title: 'Rechnung') }
    let(:invitation) { invitation_for(guest.email, doomed, second) }

    before { invitation }

    def expect_joined_beside_the_delete
      expect(Conversation.where(id: doomed.id)).not_to exist
      expect(rows_of(doomed)).to eq(posts: 0, participants: 0, notifications: 0)
      expect(Conversation.visible_to(User.find(guest.id)).pluck(:id)).to eq([second.id])
      expect(ConversationPost.where(conversation_id: second.id, system_event: Conversations::JoinByInvitation::SYSTEM_EVENT)
                             .pluck(:subject_user_id)).to eq([guest.id])
      expect(Invitation.find(invitation.id).accepted_at).to be_present
      expect(ConversationInvitation.where(invitation_id: invitation.id).pluck(:conversation_id)).to eq([second.id])
    end

    it 'joins the conversation that still stands when the delete took the other one while it waited' do
      ready = Queue.new
      release = Queue.new
      hold_delete(ready, release)

      deleting, = in_thread(:delete) { delete(doomed, as: creator) }
      Timeout.timeout(10) { ready.pop }
      accepting, accepting_pid = in_thread(:accept) { accept(invitation, as: guest) }

      # The statement that reads the conversations of the invitation (its text
      # is cut short there: the columns of both tables come first).
      expect(waiting_statement(accepting_pid)).to match(/\ASELECT "conversation_invitations"\./)

      release << true
      finish(deleting, accepting)
      expect(deleting.value).to be_success
      expect(accepting.value).to be_success
      expect_joined_beside_the_delete
    ensure
      stop([deleting, accepting], [accepting_pid], release)
    end

    it 'lets the delete wait for the acceptance, take the row it wrote and leave the invitation accepted' do
      ready = Queue.new
      release = Queue.new
      hold(Conversations::JoinByInvitation, :call, :accept, ready, release)

      accepting, = in_thread(:accept) { accept(invitation, as: guest) }
      Timeout.timeout(10) { ready.pop }
      deleting, deleting_pid = in_thread(:delete) { delete(doomed, as: creator) }

      expect(waiting_statement(deleting_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

      release << true
      finish(accepting, deleting)
      expect(accepting.value).to be_success
      expect(deleting.value).to be_success
      expect_joined_beside_the_delete
    ensure
      stop([accepting, deleting], [deleting_pid], release)
    end
  end

  it 'waits for a mail log written meanwhile, keeps its e-mail row and deletes the inbox rows' do
    conversation = conversation_with(creator, colleague)
    write(conversation, by: creator)
    mailed = row_about(conversation, colleague, channel: 'email')
    expect(Notification.where(notifiable_id: conversation.id).group(:channel).count)
      .to eq('in_app' => 1, 'email' => 1)
    ready = Queue.new
    release = Queue.new

    logging, = in_thread(:log) do
      ActiveRecord::Base.transaction do
        create(:email_log, organisation: organisation, notification: Notification.find(mailed.id)).id.tap do
          ready << true
          release.pop
        end
      end
    end
    Timeout.timeout(10) { ready.pop }
    deleting, deleting_pid = in_thread(:delete) { delete(conversation, as: creator) }

    expect(waiting_statement(deleting_pid)).to match(/FROM "notifications"/).and match(/FOR UPDATE/)

    release << true
    finish(logging, deleting)
    log_id = logging.value
    expect(deleting.value).to be_success

    expect(Conversation.where(id: conversation.id)).not_to exist
    expect(Notification.where(notifiable_id: conversation.id).pluck(:id, :channel)).to eq([[mailed.id, 'email']])
    expect(EmailLog.find(log_id).notification_id).to eq(mailed.id)
  ensure
    stop([logging, deleting], [deleting_pid], release)
  end
end
