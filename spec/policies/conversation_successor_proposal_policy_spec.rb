# frozen_string_literal: true

require 'rails_helper'

# What: ConversationSuccessorProposalPolicy, who may propose a successor for the
#   conversations of an organisation in which somebody is alone.
# Why: only an account admin of the organisation of the request. Proposing
#   reads no conversation; the admin term stands here and never in
#   ConversationPolicy. The switch is asked by the doors, not here.
# Each refusal stands next to a yes, and a person is loaded fresh after their
#   membership changed (User#active_member_of_organisation? remembers a yes).
RSpec.describe ConversationSuccessorProposalPolicy, :conversations_on, type: :policy do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:admin) { member_of(organisation, role: role_in(organisation, title: Role::ACCOUNT_ADMIN_TITLE)) }
  let(:member) { member_of(organisation) }

  after { ActsAsTenant.current_tenant = nil }

  def role_in(org, **attributes)
    ActsAsTenant.with_tenant(org) { create(:role, organisation: org, **attributes) }
  end

  def member_of(org, active: true, role: nil)
    user = create(:user)
    ActsAsTenant.with_tenant(org) do
      create(:membership, user: user, organisation: org, role: role || role_in(org), active: active)
    end
    User.find(user.id)
  end

  def answers(user, tenant: organisation)
    ActsAsTenant.with_tenant(tenant) do
      policy = described_class.new(user, ConversationSuccessorProposal)
      [policy.create?, policy.new?]
    end
  end

  it 'says yes to an active account admin of the organisation of the request' do
    expect(answers(admin)).to eq([true, true])
  end

  it 'says no to a member who is no account admin, beside the admin' do
    expect(answers(admin)).to eq([true, true])
    expect(answers(member)).to eq([false, false])
  end

  it 'says no to an account admin whose membership is deactivated' do
    expect(answers(admin)).to eq([true, true])
    Membership.find_by!(user_id: admin.id, organisation_id: organisation.id).update_columns(active: false)

    expect(answers(User.find(admin.id))).to eq([false, false])
  end

  it 'says no under the tenant of an organisation the admin is no admin of' do
    member_of(other_organisation).tap do |elsewhere|
      expect(answers(elsewhere, tenant: other_organisation)).to eq([false, false])
    end
    expect(answers(admin, tenant: other_organisation)).to eq([false, false])
    expect(answers(admin)).to eq([true, true])
  end

  it 'says no where no organisation is set' do
    expect(answers(admin)).to eq([true, true])
    expect([described_class.new(admin, ConversationSuccessorProposal).create?,
            described_class.new(admin, ConversationSuccessorProposal).new?]).to eq([false, false])
  end

  # The doors ask the switch (spec/services/conversations_spec.rb lists them);
  # the policy answers the same whether conversations are on or off.
  it 'answers the same whether conversations are on or off' do
    expect(answers(admin)).to eq([true, true])
    expect(answers(member)).to eq([false, false])

    switch_conversations(on: false)
    expect(answers(User.find(admin.id))).to eq([true, true])
    expect(answers(User.find(member.id))).to eq([false, false])
  end
end
