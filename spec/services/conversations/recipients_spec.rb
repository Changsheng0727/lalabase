# frozen_string_literal: true

require 'rails_helper'

# What:  the people somebody may write to in a new conversation
#        (Conversations::Recipients): the active members they may see and the
#        active account admins, never themselves, never the whole organisation.
# Why:   the form that starts a conversation lists these people, and the writer
#        looks every recipient up among them. An organisation holds people who
#        must not learn of each other (two customers of an agency); a form that
#        listed every member would tell them.
RSpec.describe Conversations::Recipients, :ci_guard, type: :service do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:other_organisation) { create(:organisation, name: 'Süd GmbH') }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:shared) { create(:project, organisation: organisation) }
  let(:elsewhere) { create(:project, organisation: organisation) }

  let(:admin) { person(admin_role) }
  let(:second_admin) { person(admin_role) }
  # Two people of the same project, one of another project, one of none.
  let(:colleague) { person(member_role, projects: [shared]) }
  let(:teammate) { person(member_role, projects: [shared]) }
  let(:stranger) { person(member_role, projects: [elsewhere]) }
  let(:customer) { person(member_role) }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause { [admin, second_admin, colleague, teammate, stranger, customer] }
  end

  after { ActsAsTenant.current_tenant = nil }

  def person(role, projects: [], active: true)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role, active: active)
    projects.each { |project| create(:project_permission, user: user, project: project, tickets_access: 'read_only') }
    user
  end

  def offered(user)
    Prosopite.pause { described_class.for(user: user, organisation: organisation).pluck(:id) }
  end

  it 'offers an account admin every active member but themselves' do
    expect(offered(admin)).to match_array([second_admin, colleague, teammate, stranger, customer].map(&:id))
  end

  it 'offers a member the people of their projects and the account admins, not the members of other projects' do
    expect(offered(colleague)).to match_array([teammate, admin, second_admin].map(&:id))
    expect(offered(colleague)).not_to include(stranger.id, customer.id)
  end

  it 'offers a member without a project the account admins and nobody else' do
    expect(offered(customer)).to match_array([admin.id, second_admin.id])
  end

  it 'offers nobody who is deactivated, and nobody of another organisation' do
    deactivated_admin = person(admin_role, active: false)
    deactivated_teammate = person(member_role, projects: [shared], active: false)
    outsider = create(:user)
    ActsAsTenant.with_tenant(other_organisation) do
      create(:membership, user: outsider, organisation: other_organisation, active: true,
                          role: create(:admin_role, organisation: other_organisation))
    end

    [admin, colleague, customer].each do |asker|
      expect(offered(asker)).not_to include(deactivated_admin.id, deactivated_teammate.id, outsider.id)
    end
  end

  it 'never offers the person themselves' do
    [admin, colleague, customer].each { |asker| expect(offered(asker)).not_to include(asker.id) }
  end

  it 'answers the same from inside another tenant and without one' do
    under_own = offered(colleague)

    under_other = ActsAsTenant.with_tenant(other_organisation) { offered(colleague) }
    without = ActsAsTenant.without_tenant { offered(colleague) }

    expect([under_other.sort, without.sort]).to eq([under_own.sort, under_own.sort])
  end
end
