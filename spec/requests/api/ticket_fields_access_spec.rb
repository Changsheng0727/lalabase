# frozen_string_literal: true

require 'rails_helper'

# What: the fields of a project's tickets on the token surfaces, their names, labels and
#   options, the status keys among them: GET /api/v1/projects/:id/ticket_attribute_definitions,
#   meta.available_statuses of GET /api/v1/projects/:id/tickets and of the MCP tool list_tickets.
# Why: they are the project's own words (a status "Kunde zahlt nicht", a select of customer
#   names) and they belong to its tickets. Until 2026-12-03 all three handed them to anybody
#   who could open the project, a reader of its documents alone included: the rows went
#   through the ticket scope, the vocabulary did not.
RSpec.describe 'Ticket fields on the token surfaces', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Projekt Zeder') } }
  let(:reader) { create(:user) }    # reads the tickets
  let(:librarian) { create(:user) } # reads the documents and nothing else
  let(:admin) { create(:user) }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def member(user, role: create(:role, organisation: organisation))
    create(:membership, user: user, organisation: organisation, role: role, active: true)
  end

  before do
    Prosopite.pause do
      in_org do
        member(reader)
        member(librarian)
        member(admin, role: create(:admin_role, organisation: organisation))
        create(:project_permission, user: reader, project: project, tickets_access: :read_only)
        create(:project_permission, user: librarian, project: project, documents_access: :read_only)
        create(:ticket_attribute_definition,
               project: project, name: 'status', field_type: 'select', position: 1,
               labels: { 'de' => 'Status', 'en' => 'Status' },
               options: { 'allowed_values' => [
                 { 'value' => 'angebot_raus', 'labels' => { 'de' => 'Angebot raus' } },
                 { 'value' => 'kunde_zahlt_nicht', 'labels' => { 'de' => 'Kunde zahlt nicht' } }
               ] })
        create(:ticket_attribute_definition, project: project, name: 'kundennummer', field_type: 'text', position: 2,
                                             labels: { 'de' => 'Kundennummer Zeder AG' })
        create(:ticket, project: project, organisation: organisation, title: 'Mahnung schreiben')
      end
    end
  end

  def token_for(owner)
    build(:personal_access_token, user: owner, organisations: [organisation]).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  def rest(owner, path)
    get path, headers: { 'Authorization' => "Bearer #{token_for(owner).token}" }
    response.parsed_body
  end

  def list_tickets(owner)
    post '/api/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/call',
                               params: { name: 'list_tickets', arguments: { project_id: project.id } } }.to_json,
                     headers: { 'Authorization' => "Bearer #{token_for(owner).token}", 'CONTENT_TYPE' => 'application/json' }
    result = response.parsed_body['result']
    expect(result['isError']).to be_falsey, "expected an answer, got #{result.inspect}"
    JSON.parse(result.dig('content', 0, 'text'))
  end

  let(:definitions_path) { "/api/v1/projects/#{project.id}/ticket_attribute_definitions" }
  let(:tickets_path) { "/api/v1/projects/#{project.id}/tickets" }
  let(:statuses) { %w[angebot_raus kunde_zahlt_nicht] }
  # The whole answer of both lists, so nothing of the project stands beside the empty rows.
  let(:empty_list) { { 'data' => [], 'meta' => { 'page' => 1, 'per_page' => 25, 'total' => 0, 'available_statuses' => [] } } }

  describe 'for somebody who reads the tickets' do
    it 'lists the fields of the project' do
      body = rest(reader, definitions_path)

      expect(response).to have_http_status(:ok)
      expect(body['data'].pluck('name')).to eq(%w[status kundennummer])
      expect(body['data'].last['labels']).to eq('de' => 'Kundennummer Zeder AG')
    end

    it 'names the status keys beside the REST list' do
      body = rest(reader, tickets_path)

      expect(body['data'].pluck('title')).to eq(['Mahnung schreiben'])
      expect(body.dig('meta', 'available_statuses')).to eq(statuses)
    end

    it 'names the status keys beside the MCP list' do
      answer = list_tickets(reader)

      expect(answer['data'].pluck('title')).to eq(['Mahnung schreiben'])
      expect(answer.dig('meta', 'available_statuses')).to eq(statuses)
    end

    it 'does so for an account admin without a grant of their own' do
      expect(rest(admin, definitions_path)['data'].pluck('name')).to eq(%w[status kundennummer])
      expect(rest(admin, tickets_path).dig('meta', 'available_statuses')).to eq(statuses)
      expect(list_tickets(admin).dig('meta', 'available_statuses')).to eq(statuses)
    end
  end

  describe 'for somebody who opens the project and reads no tickets' do
    it 'lists no field' do
      body = rest(librarian, definitions_path)

      expect(response).to have_http_status(:ok)
      expect(body).to eq('data' => [])
    end

    it 'names no status beside the REST list, which has no rows either' do
      body = rest(librarian, tickets_path)

      expect(response).to have_http_status(:ok)
      expect(body).to eq(empty_list)
    end

    it 'names no status beside the MCP list, which has no rows either' do
      expect(list_tickets(librarian)).to eq(empty_list)
    end
  end

  # A grant that says "no tickets here" outranks a role that reads the tickets of every
  # project (AccessCheck::ProjectAccessService), for the fields as for the rows.
  it 'lists no field for a role that reads every project\'s tickets and a grant that takes them away here' do
    in_org do
      role = create(:role, organisation: organisation)
      create(:project_read_permission, role: role, area: 'tickets')
      Membership.find_by!(user: librarian, organisation: organisation).update!(role: role)
    end

    expect(rest(librarian, definitions_path)).to eq('data' => [])
    expect(list_tickets(librarian).dig('meta', 'available_statuses')).to eq([])
  end
end
