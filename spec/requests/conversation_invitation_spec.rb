# frozen_string_literal: true

require 'rails_helper'

# An invitation sent for a conversation (P8 of the conversations plan): whoever
# accepts it joins the organisation as a guest and the conversation as a
# participant, through every door an invitation is accepted at. A guest takes
# no seat, sees the whole history and is named in a system entry.
#
# The doors are the table of invitation_acceptance_doors_spec.rb; a new door
# joins both.
RSpec.describe 'An invitation into a conversation', :ci_guard, :conversations_on, type: :request do
  let(:organisation) { create(:organisation) }
  let(:inviter) { create(:user, first_name: 'Ida', last_name: 'Einladend') }
  let(:colleague) { create(:user) }
  let(:invited_email) { 'kunde.neu@example.com' }
  let(:password) { 'securePassword1!' }
  let(:conversation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:conversation, organisation: organisation, creator: inviter).tap do |conversation|
        create(:conversation_participant, conversation: conversation, user: inviter)
        create(:conversation_participant, conversation: conversation, user: colleague, added_by: inviter)
        create(:conversation_post, conversation: conversation, user: inviter, body: 'Der Stand vor der Einladung.')
      end
    end
  end
  let(:invitation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, conversation_only: true,
                          role: Role.guest_for(organisation), sent_at: 1.hour.ago).tap do |invitation|
        create(:conversation_invitation, invitation: invitation, conversation: conversation, added_by: inviter)
      end
    end
  end

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: inviter, organisation: organisation)
      create(:membership, user: colleague, organisation: organisation)
    end
    invitation
    allow(Conversations::LiveSignal).to receive(:call)
  end

  def accept_on_the_page
    patch organisation_accept_invitation_path(organisation_id: organisation.id), params: {
      invitation: { token: invitation.token, password: password, password_confirmation: password,
                    first_name: 'Klara', last_name: 'Kundin', terms_accepted: '1' }
    }
  end

  def accept_on_the_page_signed_in
    patch organisation_accept_invitation_path(organisation_id: organisation.id),
          params: { invitation: { token: invitation.token, terms_accepted: '1' } }
  end

  def sign_up_with_the_token
    post user_registration_path, params: {
      token: invitation.token,
      user: { first_name: 'Klara', last_name: 'Kundin', password: password, password_confirmation: password,
              terms_accepted: '1' }
    }.merge(bot_trap_params)
  end

  def invitee
    User.find_by(email: invited_email)
  end

  def entries
    ActsAsTenant.with_tenant(organisation) { conversation.conversation_posts.where(kind: 'system').to_a }
  end

  doors = {
    'the acceptance page, new account' => [:accept_on_the_page, true],
    'the acceptance page, an account outside the organisation, signed in' => [:accept_on_the_page_signed_in, false],
    'the sign-up form with a token, new account' => [:sign_up_with_the_token, true]
  }.freeze

  doors.each do |door, (walk, creates_account)|
    describe door do
      let!(:existing_account) do
        next if creates_account

        create(:user, email: invited_email, first_name: 'Klara', last_name: 'Kundin')
      end

      before { sign_in existing_account unless creates_account }

      it 'joins as a guest: the guest role, which is not billable' do
        send(walk)

        expect(response).to have_http_status(:redirect)
        membership = Membership.find_by(user_id: invitee.id, organisation_id: organisation.id)
        expect(membership).to have_attributes(active: true)
        role = ActsAsTenant.with_tenant(organisation) { membership.role }
        expect(role).to have_attributes(title: Role::GUEST_TITLE, billable: false)
      end

      it 'takes no seat: no seat event, written or written in between' do
        expect { send(walk) }.not_to change(SeatEvent, :count)
      end

      it 'takes part in the conversation and reads its whole history' do
        send(walk)

        ActsAsTenant.with_tenant(organisation) do
          expect(conversation.visible_to?(invitee)).to be(true)
          bodies = ConversationPost.visible_to(invitee).where(conversation_id: conversation.id, kind: 'message')
                                   .map(&:plain_text_version)
          expect(bodies).to eq(['Der Stand vor der Einladung.'])
          expect(conversation.conversation_participants.find_by(user_id: invitee.id).added_by_id).to eq(inviter.id)
        end
      end

      it 'writes one system entry that names the person and the invitation, and tells the open pages' do
        send(walk)

        expect(entries.map { |entry| entry.attributes.slice('system_event', 'user_id', 'subject_user_id', 'invitation_id') })
          .to eq([{ 'system_event' => 'invitation_accepted', 'user_id' => invitee.id,
                    'subject_user_id' => invitee.id, 'invitation_id' => invitation.id }])
        expect(Conversations::LiveSignal).to have_received(:call)
          .with(conversation_id: conversation.id, position: entries.first.position, organisation: organisation)
      end
    end
  end

  it 'shows the role collision on sign-up and leaves the invitation pending' do
    ActsAsTenant.with_tenant(organisation) do
      guest_role = invitation.role
      invitation.update!(role: nil)
      guest_role.destroy!
      create(:role, organisation: organisation).update_column(:title, Role::GUEST_TITLE)
    end

    sign_up_with_the_token

    expect(response).to redirect_to(root_path)
    expect(flash[:alert]).to eq(I18n.t('flash.accept_invitations.guest_role_taken'))
    expect(invitee).to be_nil
    ActsAsTenant.with_tenant(organisation) { expect(invitation.reload).not_to be_accepted }
  end

  it 'shows the entry with the name of the person in the conversation' do
    accept_on_the_page
    sign_in inviter

    get organisation_conversation_path(organisation_id: organisation.id, id: conversation.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Der Stand vor der Einladung.')
    expect(response.body).to include("#{invitee.display_name} hat die Einladung angenommen und nimmt jetzt teil.")
  end
end
