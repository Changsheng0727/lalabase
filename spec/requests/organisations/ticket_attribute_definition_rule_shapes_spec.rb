# frozen_string_literal: true

require 'rails_helper'

# The rules of a ticket field have a shape (TicketAttributeDefinition::RuleShape). The
# form of a field refuses a rule of another shape like any other invalid field: 422, the
# edit form with the message, nothing stored. A rule stored in another shape anyway
# counts as not set, so the tickets of the project still take a change of a custom
# attribute and still render, and so do the list of fields and the form of a field.
#
# The form's "required" box and the readers agree: ticked, the flag is stored as true and
# the tickets of the project need the field; unticked, it is stored as false. The box and
# the list's badge read the flag as the tickets do.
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

    it 'saves what the form of a field sends, the flag as true' do
      save_field(validation_rules: { required: 'true', min_length: '2', max_length: '40' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to eq('required' => true, 'min_length' => '2', 'max_length' => '40')
    end

    it 'stores an unticked box as false' do
      definition.update_columns(validation_rules: { 'required' => true })

      save_field(validation_rules: { required: 'false', min_length: '', max_length: '' })

      expect(response).to redirect_to(organisation_project_ticket_attribute_definitions_path(organisation, project))
      expect(stored_rules['validation_rules']).to include('required' => false)
    end

    it 'makes a field ticked in the form required on the tickets of the project' do
      save_field(validation_rules: { required: 'true', min_length: '', max_length: '' })

      ActsAsTenant.with_tenant(organisation) do
        expect(Ticket.find(ticket.id).update(custom_attributes: { 'probe_field' => '' })).to be(false)
        expect(Ticket.find(ticket.id).update(custom_attributes: { 'probe_field' => 'value' })).to be(true)
      end
    end
  end

  describe 'the form and the list of fields' do
    let(:box_name) { 'ticket_attribute_definition[validation_rules][required]' }

    def edit_page
      get edit_organisation_project_ticket_attribute_definition_path(organisation, project, definition)
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    def badge_shown?
      get organisation_project_ticket_attribute_definitions_path(organisation, project)
      expect(response).to have_http_status(:ok)
      row = Nokogiri::HTML(response.body).at_css("turbo-frame#attribute_#{definition.id}")
      row.text.include?(I18n.t('views.organisations.ticket_attribute_definitions.index.required_badge'))
    end

    { 'true' => true, 'the text "true"' => 'true', 'false' => false, 'the text "false"' => 'false' }.each do |name, flag|
      ticked = [true, 'true'].include?(flag)

      it "#{ticked ? 'ticks' : 'leaves unticked'} the box and #{ticked ? 'shows' : 'leaves out'} the badge for #{name}" do
        definition.update_columns(validation_rules: { 'required' => flag })

        box = edit_page.at_css("input[type=checkbox][name='#{box_name}']")
        expect(box['checked'].present?).to be(ticked)
        expect(badge_shown?).to be(ticked)
      end
    end

    it 'sends false for an unticked box, from a field the label does not point at' do
      page = edit_page
      fields = page.css("input[name='#{box_name}']")

      expect(fields.map { |field| [field['type'], field['value']] }).to eq([%w[hidden false], %w[checkbox true]])
      expect(page.css('#ticket_attribute_definition_validation_rules_required').map { |field| field['type'] }).to eq(['checkbox'])
    end

    it 'renders both pages with each rules column stored as something other than a hash' do
      definition.update_columns(visibility_rules: ['x'], validation_rules: ['x'])

      expect(edit_page.at_css("input[type=checkbox][name='#{box_name}']")['checked']).to be_nil
      expect(badge_shown?).to be(false)
    end

    it 'shows the number rules of a column that also holds a rule of another shape' do
      definition.update_columns(validation_rules: { 'min_length' => '2', 'max_length' => ['x'] })

      expect(edit_page.at_css("input[name='ticket_attribute_definition[validation_rules][min_length]']")['value']).to eq('2')
      expect(edit_page.at_css("input[name='ticket_attribute_definition[validation_rules][max_length]']")['value']).to be_nil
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
