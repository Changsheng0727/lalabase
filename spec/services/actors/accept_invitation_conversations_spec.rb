# frozen_string_literal: true

require 'rails_helper'

# The cases of an invitation sent for conversations that one door is enough
# for (the doors: spec/requests/conversation_invitation_spec.rb).
RSpec.describe Actors::AcceptInvitation, 'for conversations', :ci_guard, type: :service do
  let(:organisation) { create(:organisation) }
  let(:inviter) { create(:user) }
  let(:conversation) { conversation_with(inviter) }

  before do
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: inviter, organisation: organisation)
    allow(Conversations::LiveSignal).to receive(:call)
  end

  def conversation_with(*people)
    create(:conversation, organisation: organisation, creator: people.first).tap do |conversation|
      people.each { |person| create(:conversation_participant, conversation: conversation, user: person) }
    end
  end

  def invite(email, *conversations, role: Role.guest_for(organisation))
    create(:invitation, organisation: organisation, email: email, inviter: inviter, role: role, conversation_only: true,
                        sent_at: 1.hour.ago).tap do |invitation|
      conversations.each do |conversation|
        create(:conversation_invitation, invitation: invitation, conversation: conversation, added_by: inviter)
      end
    end
  end

  def accept(invitation, as:)
    described_class.new(invitation: invitation, current_user: as).call
  end

  def entries(conversation)
    conversation.conversation_posts.where(kind: 'system')
  end

  it 'joins every conversation the invitation was sent for, one entry in each' do
    second = conversation_with(inviter)
    guest = create(:user)
    invitation = invite(guest.email, conversation, second)

    expect(accept(invitation, as: guest)).to be_success

    expect(Conversation.visible_to(guest).pluck(:id)).to contain_exactly(conversation.id, second.id)
    expect(ConversationPost.where(kind: 'system', subject_user_id: guest.id).group(:conversation_id).count)
      .to eq(conversation.id => 1, second.id => 1)
    expect(Conversations::LiveSignal).to have_received(:call).twice
  end

  it 'starts a guest with nothing unread: the read mark stands at the entry that says they joined' do
    guest = create(:user)

    accept(invite(guest.email, conversation), as: guest)

    entry = entries(conversation).find_by!(system_event: 'invitation_accepted', subject_user_id: guest.id)
    expect(Conversation.find(conversation.id).read_position_of(guest)).to eq(entry.position)
  end

  describe 'the role' do
    let(:guest) { create(:user) }

    it 'falls back to the guest role, never the default role, when the named role went away' do
      named = create(:role, organisation: organisation, title: 'Kundschaft')
      invitation = invite(guest.email, conversation, role: named)
      invitation.update_column(:role_id, nil)

      accept(invitation, as: guest)

      expect(Membership.find_by(user: guest, organisation: organisation).role).to be_guest
    end

    it 'gives the role the invitation names' do
      named = create(:role, organisation: organisation, title: 'Kundschaft')

      accept(invite(guest.email, conversation, role: named), as: guest)

      expect(Membership.find_by(user: guest, organisation: organisation).role).to eq(named)
    end

    it 'refuses, and writes nothing, while a billable role holds the guest name' do
      taken = create(:role, organisation: organisation, title: 'Kundschaft')
      invitation = invite(guest.email, conversation, role: nil)
      taken.update_column(:title, Role::GUEST_TITLE)

      result = accept(invitation, as: guest)

      expect(result).not_to be_success
      expect(result.errors.join).to eq(I18n.t('flash.accept_invitations.guest_role_taken'))
      expect(Membership.exists?(user: guest, organisation: organisation)).to be(false)
      expect(conversation.visible_to?(guest)).to be(false)
      expect(invitation.reload.accepted_at).to be_nil
    end

    it 'keeps the default role for an invitation into the organisation alone' do
      invitation = create(:invitation, organisation: organisation, email: guest.email, inviter: inviter,
                                       sent_at: 1.hour.ago)
      invitation.update_column(:role_id, nil)

      accept(invitation, as: guest)

      role = Membership.find_by(user: guest, organisation: organisation).role
      expect(role).to eq(organisation.find_or_create_default_role)
      expect(role).not_to be_guest
    end
  end

  describe 'an account that is a member already' do
    let(:member) { create(:user) }
    let(:member_role) { create(:role, organisation: organisation, title: 'Projektleitung') }

    before { create(:membership, user: member, organisation: organisation, role: member_role) }

    it 'joins the conversation and keeps its membership and its role' do
      invitation = invite(member.email, conversation)

      expect { accept(invitation, as: member) }.not_to change(Membership, :count)

      expect(Membership.find_by(user: member, organisation: organisation).role).to eq(member_role)
      expect(conversation.visible_to?(member)).to be(true)
      expect(invitation.reload.accepted_at).to be_present
    end

    # A participation that ended with a message unread leaves its row stored
    # (Conversations::EndParticipation): joining again marks it read, as adding
    # does (Actors::AddConversationParticipant), so the old count does not come back.
    it 'marks a row left from an earlier participation as read' do
      create(:conversation_participant, conversation: conversation, user: member)
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Hallo' },
                                      current_user: inviter)
      left_row = Notification.find_by!(notifiable: conversation, recipient_id: member.id)
      expect(left_row).to be_unread
      ConversationParticipant.where(conversation_id: conversation.id, user_id: member.id).delete_all

      expect(accept(invite(member.email, conversation), as: member)).to be_success

      expect(left_row.reload).to be_state_read
    end

    # The row is read, so the page must not call every message new either.
    it 'starts the person who joins again with the read mark at the entry, as being added does' do
      create(:conversation_participant, conversation: conversation, user: member)
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Hallo' },
                                      current_user: inviter)
      ConversationParticipant.where(conversation_id: conversation.id, user_id: member.id).delete_all

      accept(invite(member.email, conversation), as: member)

      entry = entries(conversation).find_by!(system_event: 'invitation_accepted', subject_user_id: member.id)
      expect(Conversation.find(conversation.id).read_position_of(member)).to eq(entry.position)
    end

    it 'records the acceptance and no role assignment: the role did not change' do
      accept(invite(member.email, conversation), as: member)

      activity = UserActivity.find_by!(user_id: member.id, action: UserActivity::ACTIONS.fetch(:invitation_accepted))
      expect(activity.metadata).to include('membership_retained' => true, 'granted_role_id' => nil, 'role_fallback' => false)
      actions = UserActivity.where(user_id: member.id).pluck(:action)
      expect(actions).to include(UserActivity::ACTIONS.fetch(:invitation_accepted))
      expect(actions).not_to include(UserActivity::ACTIONS.fetch(:role_assigned))
    end

    [Membership, Admin::Membership].each do |membership_class|
      it "revokes pending conversation invitations when #{membership_class} removes the member" do
        pending = invite(member.email.upcase, conversation)
        second_pending = invite(member.email, conversation)
        pending.update_column(:email, "\t#{member.email.upcase} ")
        accepted = invite(member.email, conversation)
        accept(accepted, as: member)
        ordinary = create(:invitation, organisation: organisation, email: member.email)
        unrelated = invite(inviter.email, conversation)
        other_org = create(:organisation)
        outside = ActsAsTenant.with_tenant(other_org) do
          create(:invitation, organisation: other_org, email: member.email, conversation_only: true)
        end

        membership = membership_class.find_by!(user_id: member.id, organisation_id: organisation.id)
        statements = capture_sql { membership.destroy! }

        # One DELETE when the participation in the conversation ends (what that leaves
        # without a conversation, Conversations::EndParticipation), one for the rest after
        # the membership row (ConversationInvitationRevocation): a set each, never one per
        # invitation.
        expect(statements.grep(/\ADELETE FROM "invitations"/).size).to eq(2)

        expect(accept(pending, as: member)).not_to be_success
        expect(Membership.exists?(user: member, organisation: organisation)).to be(false)
        expect(Invitation.where(id: [pending, second_pending, accepted, ordinary, unrelated]).pluck(:id))
          .to contain_exactly(accepted.id, ordinary.id, unrelated.id)
        ActsAsTenant.with_tenant(other_org) { expect(outside.reload).not_to be_accepted }
      end
    end

    it 'is refused while deactivated, and nothing is written' do
      Membership.find_by(user: member, organisation: organisation).update!(active: false)
      invitation = invite(member.email, conversation)

      result = accept(invitation, as: member)

      expect(result).not_to be_success
      expect(result.errors.join).to eq(I18n.t('flash.accept_invitations.membership_inactive'))
      expect(Membership.find_by(user: member, organisation: organisation).active).to be(false)
      expect(conversation.conversation_participants.exists?(user_id: member.id)).to be(false)
      expect(invitation.reload.accepted_at).to be_nil
      expect(Conversations::LiveSignal).not_to have_received(:call)
    end

    it 'gets no second row and no entry where it takes part already' do
      create(:conversation_participant, conversation: conversation, user: member)

      expect(accept(invite(member.email, conversation), as: member)).to be_success

      expect(conversation.conversation_participants.where(user_id: member.id).count).to eq(1)
      expect(entries(conversation)).to be_empty
      expect(Conversations::LiveSignal).not_to have_received(:call)
    end

    it 'is refused as before for an invitation into the organisation alone' do
      invitation = create(:invitation, organisation: organisation, email: member.email, inviter: inviter,
                                       sent_at: 1.hour.ago)

      expect(accept(invitation, as: member)).not_to be_success
      expect(Membership.where(user: member, organisation: organisation).count).to eq(1)
    end
  end

  # The delete of a conversation takes an open invitation sent for it alone
  # (Invitation.delete_left_by_conversations!), but never waits for one: an
  # acceptance that holds it keeps it, without its last target. The database's
  # cascade leaves it in that state here.
  it 'refuses a conversation invitation whose last target disappeared' do
    guest = create(:user)
    invitation = invite(guest.email, conversation, role: nil)
    Conversation.where(id: conversation.id).delete_all

    expect(accept(invitation, as: guest)).not_to be_success
    expect(invitation.reload).not_to be_accepted
    expect(Membership.exists?(user: guest, organisation: organisation)).to be(false)
  end

  # The invitation's own sent_at is the newest of its rows'. The conversation that sent
  # it last can be deleted, and its row with it: the period left elsewhere may have ended
  # while the invitation still reads as sent in time. Nothing can be joined then, and the
  # acceptance refuses with the sentence the join says for it (a sentence, as the
  # acceptance page shows it), as the pages with the token refuse the token.
  it 'refuses an invitation no period of which runs any more' do
    guest = create(:user)
    later = conversation_with(inviter)
    invitation = invite(guest.email, conversation, later)
    ConversationInvitation.where(invitation_id: invitation.id, conversation_id: conversation.id)
                          .update_all(sent_at: (Invitation::VALIDITY + 1.hour).ago)
    later.destroy!

    result = accept(invitation, as: guest)

    expect(result.errors).to eq([I18n.t('flash.accept_invitations.invalid_invitation')])
    expect(invitation.reload).not_to be_accepted
    expect(Membership.exists?(user: guest, organisation: organisation)).to be(false)
  end

  it 'keeps remaining targets when one conversation disappears' do
    guest = create(:user)
    other = conversation_with(inviter)
    invitation = invite(guest.email, conversation, other, role: nil)
    conversation.destroy!

    expect(accept(invitation, as: guest)).to be_success
    expect(other.visible_to?(guest)).to be(true)
    expect(Membership.find_by!(user: guest, organisation: organisation).role).to be_guest
  end

  it 'requires a conversation-specific invitation before linking a target' do
    ordinary = create(:invitation, organisation: organisation)
    link = build(:conversation_invitation, invitation: ordinary, conversation: conversation)

    expect(link).not_to be_valid
    expect(link.errors[:invitation]).to be_present
  end

  # The acceptance asks once whether the invitation can still be accepted, and joins the
  # conversations whose period ran at that same moment: making an account takes time
  # (its password is hashed), and a period that ended meanwhile must not refuse an
  # acceptance the check let through.
  describe 'in the last second of its period' do
    include ActiveSupport::Testing::TimeHelpers

    after { travel_back }

    it 'joins the conversation however long making the account takes' do
      invitation = invite('neu@example.com', conversation)
      last_second = Invitation::VALIDITY.ago + 1.second
      invitation.update_columns(sent_at: last_second)
      ConversationInvitation.where(invitation_id: invitation.id).update_all(sent_at: last_second)
      allow(User).to receive(:new).and_wrap_original do |original, *arguments, **options|
        travel(2.seconds)
        original.call(*arguments, **options)
      end

      result = described_class.new(invitation: invitation, current_user: nil, password: 'securePassword1!',
                                   password_confirmation: 'securePassword1!', first_name: 'Klara', last_name: 'Kundin').call

      expect(result).to be_success
      expect(Conversation.visible_to(User.find_by!(email: 'neu@example.com')).pluck(:id)).to eq([conversation.id])
    end
  end

  it 'brings nobody into a conversation after the invitation was withdrawn' do
    guest = create(:user)
    invitation = invite(guest.email, conversation)
    invitation.destroy!

    expect(ConversationInvitation.where(conversation_id: conversation.id)).to be_empty
    expect(conversation.visible_to?(guest)).to be(false)
  end
end
