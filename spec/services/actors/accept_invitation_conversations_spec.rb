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
    create(:invitation, organisation: organisation, email: email, inviter: inviter, role: role,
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

    it 'records the acceptance and no role assignment: the role did not change' do
      accept(invite(member.email, conversation), as: member)

      actions = UserActivity.where(user_id: member.id).pluck(:action)
      expect(actions).to include(UserActivity::ACTIONS.fetch(:invitation_accepted))
      expect(actions).not_to include(UserActivity::ACTIONS.fetch(:role_assigned))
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

  it 'brings nobody into a conversation after the invitation was withdrawn' do
    guest = create(:user)
    invitation = invite(guest.email, conversation)
    invitation.destroy!

    expect(ConversationInvitation.where(conversation_id: conversation.id)).to be_empty
    expect(conversation.visible_to?(guest)).to be(false)
  end
end
