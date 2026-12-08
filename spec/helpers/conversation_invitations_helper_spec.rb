# frozen_string_literal: true

require 'rails_helper'

# What:  ConversationInvitationsHelper#conversation_invite_allowed? asked where no tenant is
#        set, as the note of the form above the organisations asks it.
# Why:   the policy reads the organisation from the tenant, and the form above the
#        organisations is drawn without one: asked there bare, the question raises.
# How:   a helper spec with real memberships, the viewer stubbed as current_user.
RSpec.describe ConversationInvitationsHelper, type: :helper do
  let(:organisation) { create(:organisation) }
  let(:seat_holder) { member { create(:role, organisation: organisation) } }
  let(:guest) { member { Role.guest_for(organisation) } }

  # The rows are written under the organisation's tenant; the question is asked without one.
  def member
    ActsAsTenant.with_tenant(organisation) do
      create(:user).tap do |user|
        create(:membership, user: user, organisation: organisation, role: yield, active: true)
      end
    end
  end

  def allowed_for(user)
    allow(helper).to receive(:current_user).and_return(user)
    helper.conversation_invite_allowed?(organisation)
  end

  it 'answers for the organisation it names without a tenant, and leaves none set' do
    expect(ActsAsTenant.current_tenant).to be_nil

    expect(allowed_for(seat_holder)).to be(true)
    expect(allowed_for(guest)).to be(false)
    expect(ActsAsTenant.current_tenant).to be_nil
  end

  it 'answers no for no organisation' do
    allow(helper).to receive(:current_user).and_return(seat_holder)

    expect(helper.conversation_invite_allowed?(nil)).to be(false)
  end
end
