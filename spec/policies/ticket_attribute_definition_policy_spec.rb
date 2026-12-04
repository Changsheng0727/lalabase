# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TicketAttributeDefinitionPolicy, :ci_guard, type: :policy do
  let(:organisation) { create(:organisation) }
  let(:admin_role) do
    ActsAsTenant.with_tenant(organisation) do
      create(:role, title: 'account_admin', organisation: organisation)
    end
  end
  let(:user_role) do
    ActsAsTenant.with_tenant(organisation) do
      create(:role, title: 'Standard-Benutzer', organisation: organisation, is_default: true)
    end
  end

  let(:admin_user) { create(:user) }
  let(:regular_user) { create(:user) }
  let(:project) do
    ActsAsTenant.with_tenant(organisation) do
      create(:project, organisation: organisation)
    end
  end

  let!(:admin_membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: admin_user, organisation: organisation, role: admin_role, active: true)
    end
  end
  let!(:user_membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: regular_user, organisation: organisation, role: user_role, active: true)
    end
  end

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  describe 'manage?' do
    context 'when user is account admin' do
      it 'grants access' do
        expect(described_class.new(admin_user, project).manage?).to be_truthy
      end
    end

    context 'when user is regular user' do
      it 'denies access' do
        expect(described_class.new(regular_user, project).manage?).to be_falsey
      end
    end
  end

  # Who reads the fields of a project: whoever reads its tickets. The token surfaces list
  # them and the status keys through this scope (spec/requests/api/ticket_fields_access_spec.rb).
  describe 'Scope' do
    let(:other_project) { create(:project, organisation: organisation) }
    let!(:field) { create(:ticket_attribute_definition, project: project, name: 'kundennummer') }
    let!(:other_field) { create(:ticket_attribute_definition, project: other_project, name: 'vertragsnummer') }
    let!(:foreign_field) do
      foreign = create(:organisation)
      ActsAsTenant.with_tenant(foreign) do
        create(:ticket_attribute_definition, project: create(:project, organisation: foreign), name: 'fremd')
      end
    end

    def names_for(user)
      described_class::Scope.new(user, TicketAttributeDefinition).resolve.pluck(:name)
    end

    it 'shows the fields of the projects whose tickets the user reads, and of no other' do
      create(:project_permission, user: regular_user, project: project, tickets_access: :read_only)

      expect(names_for(regular_user)).to eq(['kundennummer'])
    end

    it 'shows none to somebody who opens a project without reading its tickets' do
      create(:project_permission, user: regular_user, project: project, documents_access: :read_only)

      expect(names_for(regular_user)).to be_empty
    end

    it 'lets a grant without tickets outrank a role that reads the tickets of every project' do
      create(:project_read_permission, role: user_role, area: 'tickets')
      create(:project_permission, user: regular_user, project: project, documents_access: :read_only)

      expect(names_for(regular_user)).to eq(['vertragsnummer'])
    end

    # The table has no tenant of its own, so "all" would be every organisation's fields.
    it 'shows an account admin every field of the organisation and none of another' do
      expect(names_for(admin_user)).to match_array(%w[kundennummer vertragsnummer])
      expect(TicketAttributeDefinition.pluck(:name)).to include(foreign_field.name)
    end

    it 'shows none to a member who was deactivated' do
      create(:project_permission, user: regular_user, project: project, tickets_access: :read_only)
      user_membership.update!(active: false)

      expect(names_for(regular_user)).to be_empty
    end
  end
end
