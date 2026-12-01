# frozen_string_literal: true

require 'rails_helper'

# What:  The field form offers its "required" box for every field type but checkbox, also
#        when the type is switched in the form.
# Type:  System spec with headless Chrome: the server renders the box hidden for a saved
#        checkbox field (spec/requests/organisations/ticket_attribute_definition_rule_shapes_spec.rb),
#        and attribute_form_controller hides and shows it on a switch of the type.
# Why:   An unticked checkbox sends nothing, so a required checkbox field could never be
#        "no": every ticket of the project would need the tick before any change.
RSpec.describe 'The required box of a ticket field', type: :system do
  before { Prosopite.pause }
  after { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let!(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let!(:definition) do
    ActsAsTenant.with_tenant(organisation) { create(:ticket_attribute_definition, project: project, name: 'probe_field') }
  end
  let(:box_label) { I18n.t('views.organisations.ticket_attribute_definitions.form.required_label') }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation), active: true)
    end
    login_as(user, scope: :user)
  end

  it 'hides the box for a checkbox field and shows it again for another type' do
    visit edit_organisation_project_ticket_attribute_definition_path(organisation, project, definition)
    expect(page).to have_field(box_label, type: 'checkbox')

    select I18n.t('attribute_types.checkbox', default: 'Checkbox'), from: 'ticket_attribute_definition[field_type]'
    expect(page).to have_no_field(box_label, type: 'checkbox')

    select I18n.t('attribute_types.text', default: 'Text'), from: 'ticket_attribute_definition[field_type]'
    expect(page).to have_field(box_label, type: 'checkbox')
  end
end
