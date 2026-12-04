# frozen_string_literal: true

require 'rails_helper'

# What: the doors of the token surfaces that open a project by its id outside the project
#   tools of MCP (those pass Mcp::ToolCall#authorized_project): the ticket list, the ticket
#   fields and the ticket write of REST, and a meeting sent to a named project (REST and the
#   MCP tool create_meeting).
# Why: a project its token's owner cannot open answers like one that does not exist, or
#   the answer tells which ids are projects of the organisation, and in which state. Until
#   2026-12-03 these doors asked something wider:
#   * REST asked ProjectPolicy#show?, which a role reading every project passes although a
#     grant shuts its holder out of this one. The ticket fields were answered that way.
#   * A meeting named "forbidden" for a project that exists, "project_archived" for an
#     archived one and "not_found" for the rest, whoever asked.
# Not here, on purpose: project_id of the glossary. The glossary right covers the whole
#   organisation, projects its holder cannot open included (Glossary::Lookup).
RSpec.describe 'A project the token owner cannot open', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:lea) { create(:user) }  # a role that reads and writes every project, shut out of one by a grant
  let(:nora) { create(:user) } # grants only
  let(:admin) { create(:user) }

  let(:open) { project_in(name: 'Offen') }
  let(:locked) { project_in(name: 'Geheimprojekt Zeder') } # lea's grant says no_access in every area
  let(:ungranted) { project_in(name: 'Ohne Freigabe') }    # nora has no grant here
  let(:shelved) { project_in(name: 'Abgelegt') }           # nora has a grant, the project is archived
  let(:missing) { SecureRandom.uuid }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def project_in(**attributes)
    in_org { create(:project, organisation: organisation, **attributes) }
  end

  def role_with(*rights)
    create(:role, organisation: organisation).tap do |role|
      rights.each do |right|
        category, action = right.split(':')
        create(:permission, role: role, category: category, action: action, allowed: true)
      end
    end
  end

  before do
    Prosopite.pause do
      in_org do
        create(:membership, user: lea, organisation: organisation, active: true,
                            role: role_with('projects:read_access_tickets_all_projects',
                                            'projects:write_access_tickets_all_projects',
                                            'projects:write_access_meetings_all_projects'))
        create(:membership, user: nora, organisation: organisation, role: role_with, active: true)
        create(:membership, user: admin, organisation: organisation, active: true,
                            role: create(:admin_role, organisation: organisation))
        create(:project_permission, user: lea, project: locked)
        [open, shelved].each do |project|
          create(:project_permission, user: nora, project: project, tickets_access: :read_write, meetings_access: :read_write)
        end
        ungranted
        shelved.archive!(admin)
      end
    end
  end

  def token_for(owner, read_only:)
    build(:personal_access_token, user: owner, organisations: [organisation], read_only: read_only).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  def rest(verb, path, owner:, params: nil)
    headers = { 'Authorization' => "Bearer #{token_for(owner, read_only: params.nil?).token}" }
    if params
      send(verb, path, params: params.to_json, headers: headers.merge('Content-Type' => 'application/json'))
    else
      send(verb, path, headers: headers)
    end
    { status: response.status, body: response.parsed_body }
  end

  def tool(name, owner:, write: false, **arguments)
    post '/api/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/call',
                               params: { name: name, arguments: arguments } }.to_json,
                     headers: { 'Authorization' => "Bearer #{token_for(owner, read_only: !write).token}",
                                'CONTENT_TYPE' => 'application/json' }
    result = response.parsed_body['result']
    { status: result['isError'] ? :refused : :ok, body: result }
  end

  def meeting(project_id)
    { title: 'Abstimmung', occurred_at: '2026-11-01T10:00:00+01:00', transcript: "Erika: Guten Tag.\n",
      project_id: project_id }
  end

  # One knock at a door, as { status:, body: }.
  def knock(door, owner, project_id)
    case door
    when :rest_ticket_list then rest(:get, "/api/v1/projects/#{project_id}/tickets", owner: owner)
    when :rest_ticket_fields then rest(:get, "/api/v1/projects/#{project_id}/ticket_attribute_definitions", owner: owner)
    when :rest_ticket_create
      rest(:post, "/api/v1/projects/#{project_id}/tickets", owner: owner, params: { ticket: { title: 'Neu' } })
    when :rest_meeting_create
      rest(:post, "/api/v1/organisations/#{organisation.id}/meetings", owner: owner, params: { meeting: meeting(project_id) })
    when :mcp_create_meeting
      tool('create_meeting', owner: owner, write: true, organisation_id: organisation.id, **meeting(project_id))
    end
  end

  def written = in_org { [Ticket.count, Meeting.count] }

  doors = {
    rest_ticket_list: 200, rest_ticket_fields: 200, rest_ticket_create: 201, rest_meeting_create: 201,
    mcp_create_meeting: :ok
  }

  doors.each do |door, success|
    describe door.to_s do
      # Without this the examples below would pass against a door that answers nobody.
      it 'opens for a project its owner can open' do
        expect(knock(door, lea, open.id)[:status]).to eq(success)
        expect(knock(door, nora, open.id)[:status]).to eq(success)
      end

      it 'answers a project a grant shuts the owner out of like one that does not exist' do
        expect(knock(door, lea, locked.id)).to eq(knock(door, lea, missing))
      end

      it 'answers a project the owner has no grant in like one that does not exist' do
        expect(knock(door, nora, ungranted.id)).to eq(knock(door, nora, missing))
      end

      it 'answers an archived project like one that does not exist, to a member with a grant in it' do
        expect(knock(door, nora, shelved.id)).to eq(knock(door, nora, missing))
      end

      it 'writes nothing behind a refusal' do
        expect do
          knock(door, lea, locked.id)
          knock(door, nora, ungranted.id)
          knock(door, nora, shelved.id)
        end.not_to(change { written })
      end
    end
  end

  describe 'the answer for a project that is not there' do
    it 'is the 404 of /api/v1 on every REST door' do
      doors.keys.grep(/\Arest_/).each do |door|
        expect(knock(door, lea, locked.id)).to eq(status: 404, body: { 'error' => 'not_found', 'code' => 'not_found' }), door.to_s
      end
    end

    # Until 2026-12-03 create_meeting answered "Translation missing: de.services.meetings.intake.not_found".
    it 'is not_found in the words of the project gate on the MCP tool' do
      answer = knock(:mcp_create_meeting, lea, locked.id)[:body]

      expect(answer.dig('content', 0, 'text')).to eq('Project not found or not accessible.')
      expect(answer['_meta']).to eq('lalabase/code' => 'not_found', 'lalabase/reason' => 'not_found')
    end
  end

  # The one state a meeting still names: an account admin opens an archived project, and
  # the policy would let them write there (Meetings::Intake#resolve_target).
  it 'tells an account admin that the project is archived' do
    answer = knock(:mcp_create_meeting, admin, shelved.id)[:body]

    expect(answer['_meta']).to include('lalabase/code' => 'refused', 'lalabase/reason' => 'project_archived')
    expect(knock(:rest_meeting_create, admin, shelved.id)[:body]).to include('code' => 'refused', 'reason' => 'project_archived')
  end

  # Readable and denied stays 403: the owner opens the project and may not write there.
  it 'keeps 403 for a write the owner may not do in a project they can open' do
    in_org { ProjectPermission.find_by!(user: nora, project: open).update!(tickets_access: :read_only, meetings_access: :read_only) }

    expect(knock(:rest_ticket_create, nora, open.id)[:status]).to eq(403)
    expect(knock(:rest_meeting_create, nora, open.id)[:status]).to eq(403)
    expect(knock(:mcp_create_meeting, nora, open.id)[:body].dig('_meta', 'lalabase/code')).to eq('forbidden')
  end
end
