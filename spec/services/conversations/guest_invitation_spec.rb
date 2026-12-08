# frozen_string_literal: true

require 'rails_helper'

# What:  Conversations::GuestInvitation as another write calls it: the invitations taken,
#        the caller's block that locks the conversation, the link rows, all inside the
#        caller's transaction (it refuses to run outside one), with the mail after the
#        outermost commit; the lock order (the invitation row before the conversation row) in
#        Actors::StartConversation and the resend locking no conversation at all; and the
#        door of a token, which never invites.
# Why:   the acceptance of an invitation locks the invitation and then each conversation it
#        was sent for. A write that locked them the other way round could deadlock with it.
#        A mail must not go out for an invitation that was rolled back, and a later actor
#        (adding somebody to a conversation that exists) calls the same two steps.
# How:   the service and the actors called directly; the statements read from the SQL log.
RSpec.describe Conversations::GuestInvitation, :ci_guard, type: :service do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:seat_role) { create(:role, organisation: organisation) }
  let(:inviter) { member(seat_role) }
  # An account admin: always among the people somebody may write to.
  let(:reader) { member(create(:admin_role, organisation: organisation)) }
  let(:address) { 'gast.neu@example.com' }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    Actors::BaseActor.name # Actors::ActorError is defined in base_actor.rb
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after { ActsAsTenant.current_tenant = nil }

  def member(role)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    User.find(user.id)
  end

  def conversation_of(*people)
    create(:conversation, organisation: organisation, creator: people.first).tap do |conversation|
      people.each { |person| create(:conversation_participant, conversation: conversation, user: person) }
    end
  end

  def invitation_mails
    Prosopite.pause do
      ActiveJob::Base.queue_adapter.enqueued_jobs.select { |job| job[:job] <= ActionMailer::MailDeliveryJob }
                     .map { |job| ActiveJob::Arguments.deserialize(job[:args]).last[:params] }
    end
  end

  # The step another write takes for a conversation that exists.
  def invite_into(conversation, emails: [address], as: inviter)
    ApplicationRecord.transaction do
      described_class.call(conversation: conversation, emails: emails, current_user: as) do
        conversation.lock!('FOR NO KEY UPDATE')
      end
    end
  end

  def locks_in(statements)
    statements.filter_map do |sql|
      if sql.match?(/FROM "invitations".*FOR UPDATE/m) then :invitation
      elsif sql.match?(/FROM "conversations".*FOR (NO KEY )?UPDATE/m) then :conversation
      end
    end
  end

  describe 'called by another write, for a conversation that exists' do
    it 'invites, links and sends the mail once the transaction commits' do
      conversation = conversation_of(inviter, reader)
      mails_before_commit = nil

      ApplicationRecord.transaction do
        described_class.call(conversation: conversation, emails: [address], current_user: inviter) do
          conversation.lock!('FOR NO KEY UPDATE')
        end
        mails_before_commit = invitation_mails.size
      end

      invitation = Invitation.find_by!(email: address)
      expect(invitation).to have_attributes(conversation_only: true, role_id: Role.guest_for(organisation).id)
      expect(ConversationInvitation.where(conversation_id: conversation.id).pluck(:invitation_id)).to eq([invitation.id])
      expect(mails_before_commit).to eq(0)
      expect(invitation_mails).to eq([{ invitation: invitation, inviter: inviter }])
    end

    it 'leaves nothing and sends nothing when the transaction of the caller rolls back' do
      conversation = conversation_of(inviter, reader)

      ApplicationRecord.transaction do
        invite_into(conversation)
        raise ActiveRecord::Rollback
      end

      expect(Invitation.where(email: address)).to be_empty
      expect(ConversationInvitation.count).to eq(0)
      expect(invitation_mails).to be_empty
    end

    it 'links an invitation once, however often the address is named' do
      conversation = conversation_of(inviter, reader)

      invite_into(conversation, emails: [address, address.upcase])
      invite_into(conversation)

      expect(Invitation.where(email: address).count).to eq(1)
      expect(ConversationInvitation.where(conversation_id: conversation.id).count).to eq(1)
    end

    it 'refuses a guest and a member who does not take part, and writes nothing' do
      guest = member(Role.guest_for(organisation))
      bystander = member(seat_role)
      conversation = conversation_of(inviter, guest)

      [guest, bystander].each do |user|
        expect { invite_into(conversation, as: user) }.to raise_error(Actors::ActorError) { |error| expect(error.code).to eq(:forbidden) }
      end
      expect(Invitation.count).to eq(0)
    end

    # Its locks are the transaction's, and its mail waits for the commit: outside a
    # transaction each lock would end with its statement and the mail would go at once.
    it 'refuses to write outside a transaction' do
      conversation = conversation_of(inviter, reader)
      allow(Invitation.connection).to receive(:transaction_open?).and_return(false)

      expect { described_class.call(conversation: conversation, emails: [address], current_user: inviter) }
        .to raise_error(ArgumentError, /transaction/)
      expect(Invitation.count).to eq(0)
    end

    it 'links no conversation its block did not save' do
      unsaved = Conversation.new(organisation: organisation, creator: inviter)

      expect do
        ApplicationRecord.transaction do
          described_class.call(conversation: unsaved, emails: [address], current_user: inviter) { nil }
        end
      end.to raise_error(ArgumentError, /not saved/)
    end

    it 'sends the mail whichever tenant is current when the transaction commits' do
      conversation = conversation_of(inviter, reader)

      # The write runs under its organisation; the transaction around it commits under another.
      ActsAsTenant.with_tenant(other_organisation) do
        ApplicationRecord.transaction { ActsAsTenant.with_tenant(organisation) { invite_into(conversation) } }
      end

      expect(invitation_mails).to eq([{ invitation: Invitation.find_by!(email: address), inviter: inviter }])
    end

    it 'leaves the address of the inviter out' do
      conversation = conversation_of(inviter, reader)

      invitations = described_class.call(conversation: conversation, emails: [" #{inviter.email.upcase} "], current_user: inviter)

      expect(invitations.addresses).to be_empty
      expect(Invitation.count).to eq(0)
    end
  end

  # The invitation's sent_at is the newest of its rows' (its token works while one of
  # their periods runs). Two writes may run on two servers whose clocks differ by a
  # little: the later write never sets it back behind a row the earlier one wrote.
  describe 'the moment of an invitation linked again' do
    include ActiveSupport::Testing::TimeHelpers

    it 'never moves back, whatever the clock of the write that links it' do
      first = conversation_of(inviter, reader)
      invitation = invite_into(first).invitations.sole
      second = conversation_of(inviter, reader)

      travel(-20.seconds) { invite_into(second) }

      newest = ConversationInvitation.where(invitation_id: invitation.id).maximum(:sent_at)
      expect(invitation.reload.sent_at).to eq(newest)
    end
  end

  describe 'the lock order' do
    it 'locks the invitation an address already has before the conversation, when a conversation is started' do
      waiting = conversation_of(inviter, reader)
      invite_into(waiting)

      statements = capture_sql do
        Actors::StartConversation.call(organisation: organisation, current_user: inviter,
                                       params: { recipient_ids: [reader.id], invite_emails: [address], body: 'Hallo.' })
      end

      expect(locks_in(statements).first(2)).to eq(%i[invitation conversation])
    end

    it 'locks the invitation before the conversation, when another write invites into one that exists' do
      waiting = conversation_of(inviter, reader)
      invite_into(waiting)
      second = conversation_of(inviter, reader)

      expect(locks_in(capture_sql { invite_into(second) })).to eq(%i[invitation conversation])
    end

    it 'locks no conversation when an expired invitation is sent again' do
      conversation = conversation_of(inviter, reader)
      invitation = invite_into(conversation).invitations.sole
      invitation.update_column(:sent_at, (Invitation::VALIDITY + 1.hour).ago)
      ConversationInvitation.where(invitation: invitation).update_all(sent_at: invitation.sent_at)

      statements = capture_sql do
        result = Actors::ResendConversationInvitation.call(conversation: conversation, invitation_id: invitation.id,
                                                           current_user: inviter)
        expect(result).to be_success
      end

      expect(locks_in(statements)).to eq([:invitation])
    end
  end

  # Nothing after the commit turns a written conversation into "not sent" (root CLAUDE.md):
  # a mail that cannot be put on the queue is reported, and what was written stays written
  # and is announced.
  describe 'a mail that cannot be queued' do
    before do
      allow(InvitationMailer).to receive(:with).and_raise(ActiveRecord::ConnectionNotEstablished)
      allow(Rails.error).to receive(:report)
      allow(Notifications::AnnounceRows).to receive(:call).and_call_original
    end

    def reported = have_received(:report).with(an_instance_of(ActiveRecord::ConnectionNotEstablished), hash_including(handled: true))

    it 'is reported, and the conversation stays written and announced' do
      result = Actors::StartConversation.call(organisation: organisation, current_user: inviter,
                                              params: { recipient_ids: [reader.id], invite_emails: [address], body: 'Hallo.' })

      expect(result).to be_success
      expect(Conversation.count).to eq(1)
      expect(Invitation.where(email: address).count).to eq(1)
      expect(Notifications::AnnounceRows).to have_received(:call)
      expect(Rails.error).to reported
    end

    it 'is reported when an expired invitation is sent again, and the invitation stands sent' do
      conversation = conversation_of(inviter, reader)
      invitation = ActsAsTenant.with_tenant(organisation) do
        create(:invitation, organisation: organisation, email: address, inviter: inviter, conversation_only: true,
                            role: Role.guest_for(organisation), sent_at: 4.days.ago)
      end
      create(:conversation_invitation, conversation: conversation, invitation: invitation, added_by: inviter)

      result = Actors::ResendConversationInvitation.call(conversation: conversation, invitation_id: invitation.id,
                                                         current_user: inviter)

      expect(result).to be_success
      expect(invitation.reload.sent_at).to be > 1.minute.ago
      expect(Rails.error).to reported
    end
  end

  # The actor finds the row, and the service reads its invitation: an admin may
  # withdraw the invitation in between (the members page, or a membership removed).
  it 'sends nothing again for an invitation withdrawn after its row was found' do
    conversation = conversation_of(inviter, reader)
    invitation = invite_into(conversation).invitations.sole
    invitation.update_column(:sent_at, 4.days.ago)
    ConversationInvitation.where(invitation_id: invitation.id).update_all(sent_at: 4.days.ago)
    allow(described_class).to receive(:call).and_wrap_original do |original, **options|
      Invitation.where(id: invitation.id).delete_all
      original.call(**options)
    end

    result = Actors::ResendConversationInvitation.call(conversation: conversation, invitation_id: invitation.id,
                                                       current_user: inviter)

    expect(result).to be_success
    expect(Invitation.where(email: address)).to be_empty
    # The mail of the first invitation and nothing more, counted without reading the
    # invitation it names (withdrawn).
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs.count { |job| job[:job] <= ActionMailer::MailDeliveryJob }).to eq(1)
  end

  it 'sends nothing again in the demo' do
    conversation = conversation_of(inviter, reader)
    invitation = invite_into(conversation).invitations.sole
    invitation.update_column(:sent_at, 4.days.ago)
    allow(Lalabase::Demo).to receive(:enabled?).and_return(true)

    result = Actors::ResendConversationInvitation.call(conversation: conversation, invitation_id: invitation.id,
                                                       current_user: inviter)

    expect(result).not_to be_success
    expect(invitation.reload.sent_at).to be < 1.day.ago
  end

  describe 'the door of a token' do
    def start(origin:, recipients: [reader])
      Actors::StartConversation.call(organisation: organisation, current_user: inviter, origin: origin,
                                     params: { recipient_ids: recipients.map(&:id), invite_emails: [address], body: 'Hallo.' })
    end

    it 'never invites, whatever the parameters name' do
      expect(start(origin: 'token')).to be_success
      expect(start(origin: 'token', recipients: []).code).to eq(:no_recipients)

      expect(Invitation.count).to eq(0)
      expect(invitation_mails).to be_empty
      # The counterpart: the web form invites the same address.
      expect(start(origin: 'web')).to be_success
      expect(Invitation.where(email: address).count).to eq(1)
    end
  end
end
