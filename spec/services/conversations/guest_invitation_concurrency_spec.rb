# frozen_string_literal: true

require 'rails_helper'

# Two conversations started at the same moment that name the same new address, on two
# real connections with committed data. Conversations::GuestInvitation holds each address
# of the organisation for the rest of the transaction before it looks for an invitation
# (a lock that is the transaction's, taken in the order of the addresses), so the second
# start waits there and then finds the invitation the first one made: one invitation,
# linked to both conversations, one mail. Without it both looked, both found nothing, and
# the address got two invitations and two mails, one of which only one conversation knew.
#
# The first start is held inside its transaction, right after its invitation was made,
# until the example releases it. The second start is watched in pg_stat_activity, never
# timed with a sleep.
#
# Likewise "Erneut einladen" while the person accepts: the acceptance holds the invitation
# and joins the conversation, the resend waits on the invitation and then reads the row of
# the conversation again. Accepted while its period there ran, the row waits for nobody:
# nothing is sent, and the conversation does not wait again for somebody who takes part.
RSpec.describe Conversations::GuestInvitation, 'two writes of one address at once', :ci_guard do
  self.use_transactional_tests = false

  around { |example| with_test_queue_adapter { example.run } }

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
    Actors::BaseActor.name # Actors::ActorError is defined in base_actor.rb
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:first_writer) { member }
  let(:second_writer) { member }
  let(:address) { 'gast.neu@example.com' }

  def member
    create(:user).tap do |user|
      create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    end
  end

  def start_in_thread(writer, name)
    Thread.new do
      Thread.current[:invitation_run] = name
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          result = Actors::StartConversation.call(organisation: organisation, current_user: writer,
                                                  params: { invite_emails: [address], body: "Von #{name}." })
          raise "start #{name} failed: #{result.errors.inspect}" unless result.success?

          result.resource.id
        end
      end
    end
  end

  # Holds run :a right after it made its invitation, inside the transaction of the
  # start, until `release` is fed.
  def hold_run_a(ready, release)
    allow(Invitation).to receive(:create!).and_wrap_original do |original, *arguments, **options|
      answer = original.call(*arguments, **options)
      if Thread.current[:invitation_run] == :a
        ready << true
        release.pop
      end
      answer
    end
  end

  # The query of the first other backend of this database that waits for a lock, or
  # nil when none waits before the deadline.
  def waiting_query(timeout: 5)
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

  def invitation_mails
    ActiveJob::Base.queue_adapter.enqueued_jobs.count do |job|
      job[:job] <= ActionMailer::MailDeliveryJob && job[:args].first == 'InvitationMailer'
    end
  end

  it 'lets the second start wait on the address and link the invitation the first one made' do
    [first_writer, second_writer]
    # The guest role stands already: its first making is not what this example is about.
    Role.guest_for(organisation)
    ready = Queue.new
    release = Queue.new
    hold_run_a(ready, release)

    first = start_in_thread(first_writer, :a)
    Timeout.timeout(10) { ready.pop }
    second = start_in_thread(second_writer, :b)

    expect(waiting_query).to match(/pg_advisory_xact_lock/)

    release << true
    [first, second].each { |thread| raise 'a start did not end' unless thread.join(20) }

    invitations = Invitation.where(email: address).to_a
    expect(invitations.size).to eq(1)
    expect(ConversationInvitation.where(invitation_id: invitations.first.id).pluck(:conversation_id))
      .to contain_exactly(first.value, second.value)
    expect(invitation_mails).to eq(1)
  ensure
    cancel_lock_waits
    release&.<< true
    [first, second].compact.each { |thread| thread.join(5) || thread.kill }
  end

  # A write takes its moment once it holds the address: one that waited there behind
  # another write of the address never sets the invitation back behind the row that
  # write gave it (the invitation's sent_at is the newest of its rows': its token works
  # while one of their periods runs). The second start is held after it began, before it
  # asks for the address, while the first one runs to its end.
  it 'never sets the sent_at of an invitation back behind a row another write gave it' do
    [first_writer, second_writer]
    Role.guest_for(organisation)
    arrived = Queue.new
    go_on = Queue.new
    allow_any_instance_of(described_class).to receive(:hold_addresses).and_wrap_original do |original, *arguments|
      if Thread.current[:invitation_run] == :b
        arrived << true
        go_on.pop
      end
      original.call(*arguments)
    end

    second = start_in_thread(second_writer, :b)
    Timeout.timeout(10) { arrived.pop }
    first = start_in_thread(first_writer, :a)
    raise 'the first start did not end' unless first.join(20)

    go_on << true
    raise 'the second start did not end' unless second.join(20)

    invitation = Invitation.find_by!(email: address)
    expect(invitation.sent_at).to eq(ConversationInvitation.where(invitation_id: invitation.id).maximum(:sent_at))
  ensure
    go_on&.<< true
    [first, second].compact.each { |thread| thread.join(5) || thread.kill }
  end

  # A conversation of `writer` that waits for `address`, invited an hour ago.
  def waiting_for_address(writer)
    conversation = create(:conversation, organisation: organisation, creator: writer)
    create(:conversation_participant, conversation: conversation, user: writer)
    invitation = create(:invitation, organisation: organisation, email: address, inviter: writer, conversation_only: true,
                                     role: Role.guest_for(organisation), sent_at: 1.hour.ago)
    create(:conversation_invitation, conversation: conversation, invitation: invitation, added_by: writer)
    [conversation, invitation]
  end

  # The acceptance of `invitation` by a new account, held inside its transaction right
  # after it joined the conversations, until `release` is fed.
  def accept_in_thread(invitation, ready, release)
    allow(Conversations::JoinByInvitation).to receive(:call).and_wrap_original do |original, **options|
      answer = original.call(**options)
      ready << true
      release.pop
      answer
    end
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          result = Actors::AcceptInvitation.new(invitation: Invitation.find(invitation.id), current_user: nil,
                                                password: 'securePassword1!', password_confirmation: 'securePassword1!',
                                                first_name: 'Klara', last_name: 'Kundin').call
          raise "the acceptance failed: #{result.errors.inspect}" unless result.success?
        end
      end
    end
  end

  def resend_in_thread(conversation, invitation, writer)
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          Actors::ResendConversationInvitation.call(conversation: Conversation.find(conversation.id),
                                                    invitation_id: invitation.id, current_user: writer)
        end
      end
    end
  end

  it 'lets a resend that waited on an acceptance send nothing where the acceptance joined the conversation' do
    conversation, invitation = waiting_for_address(first_writer)
    ready = Queue.new
    release = Queue.new

    accepting = accept_in_thread(invitation, ready, release)
    Timeout.timeout(10) { ready.pop }
    resending = resend_in_thread(conversation, invitation, first_writer)

    expect(waiting_query).to match(/FROM "invitations"/)

    release << true
    [accepting, resending].each { |thread| raise 'a write did not end' unless thread.join(20) }

    expect(Invitation.where(email: address).pluck(:id)).to eq([invitation.id])
    expect(ConversationInvitation.where(conversation_id: conversation.id).pluck(:invitation_id)).to eq([invitation.id])
    expect(Conversation.find(conversation.id).waiting_invitations).to be_empty
    expect(invitation_mails).to eq(0)
  ensure
    cancel_lock_waits
    release&.<< true
    [accepting, resending].compact.each { |thread| thread.join(5) || thread.kill }
  end
end
