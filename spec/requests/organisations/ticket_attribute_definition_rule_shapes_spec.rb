# frozen_string_literal: true

require 'rails_helper'

# The rules of a ticket field have a shape (TicketAttributeDefinition::RuleShape). The
# form of a field refuses a rule of another shape like any other invalid field: 422, the
# edit form with the message, nothing stored. A rule stored in another shape anyway
# counts as not set, so the tickets of the project still take a change of a custom
# attribute and still render.
RSpec.describe 'Ticket field rules: their shape', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let(:admin) { ActsAsTenant.with_tenant(organisation) { create(:user) } }
  let!(:definition) do
    ActsAsTenant.with_tenant(organisation) { create(:ticket_attribute_definition, project: project, name: 'probe_field') }
  end
  let!(:ticket) do
    ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, organisation: organisation, creator: admin) }
  end

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: admin, organisation: organisation, role: create(:admin_role, organisation: organisation),
                          active: true)
    end
    sign_in admin
  end

  def save_field(rules)
    patch organisation_project_ticket_attribute_definition_path(organisation, project, definition),
          params: { ticket_attribute_definition: { field_type: 'text', labels: { de: 'Probe', en: 'Probe' } }.merge(rules) }
  end

  def stored_rules
    definition.reload.attributes.slice('visibility_rules', 'validation_rules')
  end

  describe 'saving a field' do
    {
      'attribute_equals as a list' => [{ visibility_rules: { attribute_equals: ['x'] } }, :visibility_rules],
      'ticket_type as a hash' => [{ visibility_rules: { ticket_type: { a: 'x' } } }, :visibility_rules],
      'required_if as a list' => [{ validation_rules: { required: 'true', required_if: ['x'] } }, :validation_rules],
      'min_length as a list' => [{ validation_rules: { min_length: %w[1 2] } }, :validation_rules]
    }.each do |name, (rules, column)|
      it "refuses #{name} with the edit form and stores nothing" do
        before = stored_rules

        save_field(rules)

        expect(response).to have_http_status(:unprocessable_content)
        message = definition.errors.generate_message(column, :invalid_shape)
        expect(CGI.unescapeHTML(response.body)).to include(message)
        expect(stored_rules).to eq(before)
      end
    end

    it 'refuses a new field with a rule of another shape with the form and creates nothing' do
      expect do
        post organisation_project_ticket_attribute_definitions_path(organisation, project),
             params: { ticket_attribute_definition: { field_type: 'text', labels: { de: 'Neu', en: 'New' },
                                                      validation_rules: { required_if: ['x'] } } }
      end.not_to change(TicketAttributeDefinition, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(CGI.unescapeHTML(response.body)).to include(definition.errors.generate_message(:validation_rules, :invalid_shape))
    end

    it 'saves what the form of a field sends' do
      save_field(validation_rules: { required: 'true', min_length: '2', max_length: '40' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to eq('required' => 'true', 'min_length' => '2', 'max_length' => '40')
    end
  end

  describe 'a rule stored in another shape' do
    before do
      definition.update_columns(visibility_rules: { 'attribute_equals' => ['x'] },
                                validation_rules: { 'required' => true, 'required_if' => ['x'] })
    end

    it 'leaves the tickets of the project writable through the model' do
      changed = ActsAsTenant.with_tenant(organisation) do
        Ticket.find(ticket.id).update(custom_attributes: { 'probe_field' => 'value' })
      end

      expect(changed).to be(true)
      expect(ticket.reload.custom_attributes).to include('probe_field' => 'value')
    end

    it 'leaves the tickets of the project writable through the ticket form' do
      patch organisation_project_ticket_path(organisation, project, ticket),
            params: { ticket: { custom_attributes: { probe_field: 'value' } } }

      expect(response).to redirect_to(organisation_project_tickets_path(organisation, project, ticket_id: ticket.id))
      expect(ticket.reload.custom_attributes).to include('probe_field' => 'value')
    end

    it 'renders the page of a ticket of the project' do
      get organisation_project_ticket_path(organisation, project, ticket)

      expect(response).to have_http_status(:ok)
    end
  end
end
