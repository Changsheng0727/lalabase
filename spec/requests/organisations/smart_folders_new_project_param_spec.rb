# frozen_string_literal: true

require 'rails_helper'

# The form of a new saved view opens for the project its address names. That
# value is an id and nothing else: it is looked up, as a bound value, among the
# projects the reader may select.
#
# Until 2026-11-30 the action handed it to `exists?` as the whole condition.
# `exists?` reads a list as a condition of its own, its first entry as SQL text,
# so `project_id[]=<text>` put that text into the WHERE clause of a query. Any
# signed-in member of an organisation could send it: the lookup stands in front
# of the action's rights check.
RSpec.describe 'The project of a new saved view comes from an id', :ci_guard, type: :request do
  # Valid SQL on purpose: a text the database refuses would raise, and the
  # example has to show the text arriving, not a request failing.
  let(:condition_text) { "'saved_view_probe' = 'saved_view_probe'" }
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { create(:project, organisation: organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:foreign_project) { ActsAsTenant.with_tenant(other_organisation) { create(:project, organisation: other_organisation) } }

  before do
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation), active: true)
    sign_in user
  end

  after { ActsAsTenant.current_tenant = nil }

  def open_form(project_id)
    get new_organisation_smart_folder_path(organisation), params: { project_id: project_id, context_type: 'Ticket' }
  end

  # The project the form was opened for: the hidden field of the folder itself,
  # not the echo of the address next to it.
  def form_project_id
    Nokogiri::HTML(response.body).at_css('input[name="smart_folder[project_id]"]')['value'].presence
  end

  it 'opens the form for a project the reader may select' do
    open_form(project.id)

    expect(response).to have_http_status(:ok)
    expect(form_project_id).to eq(project.id)
  end

  it 'opens the form without a project for the id of another organisation' do
    open_form(foreign_project.id)

    expect(response).to have_http_status(:ok)
    expect(form_project_id).to be_nil
  end

  it 'never reads a list as a condition' do
    project
    statements = capture_sql { open_form([condition_text]) }

    expect(statements.grep(/saved_view_probe/)).to be_empty
    expect(response).to have_http_status(:ok)
    expect(form_project_id).to be_nil
  end

  it 'never reads a list with placeholders as a condition' do
    project
    statements = capture_sql { open_form(['projects.name = ? OR TRUE', 'saved_view_probe']) }

    expect(statements.grep(/OR TRUE|saved_view_probe/)).to be_empty
    expect(response).to have_http_status(:ok)
    expect(form_project_id).to be_nil
  end
end
