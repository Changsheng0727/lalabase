# frozen_string_literal: true

require 'rails_helper'

# The participant field of the meeting form offers the contacts of the people
# directory the writer may see, and a contact picked there is saved linked
# (person_id). The id the form posts is resolved through the writer's own
# directory: what the writer may not see is saved as the plain name it came
# with, never linked. Every negative claim about a form stands next to proof
# that the form itself was rendered.
RSpec.describe 'Meeting form: people of the directory as participants', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  let(:project) { create(:project, organisation: organisation, name: 'Relaunch') }
  let!(:contact) { create(:person, organisation: organisation, name: 'Jonas Weber', company: 'Hostwerk GmbH') }
  let(:detail_frame) { { 'Turbo-Frame' => Organisations::MeetingsController::DETAIL_FRAME_ID } }

  def member_with(role, first_name:)
    user = create(:user, first_name: first_name, last_name: 'Beispiel')
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    User.find(user.id)
  end

  def role_with(*people_actions)
    role = create(:role, organisation: organisation)
    people_actions.each { |action| create(:permission, role: role, category: 'people', action: action, allowed: true) }
    role
  end

  # Meetings write in the project, plus the given people rights.
  def writer(*people_actions, first_name: 'Willi')
    member_with(role_with(*people_actions), first_name: first_name).tap do |user|
      create(:project_permission, user: user, project: project, meetings_access: :read_write)
    end
  end

  def admin
    @admin ||= member_with(create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE), first_name: 'Anna')
  end

  def new_form
    get new_organisation_project_meeting_path(organisation, project, frame: 'content'), headers: detail_frame
    expect(response).to have_http_status(:ok)
    participant_select
  end

  def edit_form(meeting)
    get edit_organisation_project_meeting_path(organisation, project, meeting, format: :turbo_stream)
    expect(response).to have_http_status(:ok)
    participant_select
  end

  # The <select> of the field; raises when the form is missing, so a negative
  # claim about its options cannot pass on a page without the field.
  def participant_select
    select = Nokogiri::HTML(response.body.gsub(%r{</?template>}, '')).at_css('select#meeting-participants-select')
    raise 'no participant field in the answer' unless select

    select
  end

  def option(select, value)
    select.at_css(%(option[value="#{value}"]))
  end

  def person_values(select)
    select.css('option').map { |node| node['value'] }.grep(/\Aperson:/)
  end

  # What the chips field posts: the blank sentinel row, then one row per chip.
  def participants_payload(*rows)
    rows.each_with_index.to_h { |row, i| [(i + 1).to_s, { user_id: '' }.merge(row)] }
        .merge('0' => { display_name: '' })
  end

  def create_meeting(*rows)
    post organisation_project_meetings_path(organisation, project),
         params: { meeting: { title: 'Hosting-Abstimmung', occurred_at: Time.current,
                              participants: participants_payload(*rows) } }
    expect(response).to have_http_status(:found)
    project.meetings.find_by!(title: 'Hosting-Abstimmung').meeting_participants.to_a
  end

  # What the field posts for the options a form selected, decoded the way
  # meeting_participants_controller.js#decodeOption does.
  def selection_payload(select)
    rows = select.css('option[selected]').map do |node|
      value = node['value'].to_s
      row = { display_name: node.text.strip }
      row[:user_id] = value.delete_prefix('user:') if value.start_with?('user:')
      row[:person_id] = value.delete_prefix('person:') if value.start_with?('person:')
      row
    end
    participants_payload(*rows)
  end

  def update_meeting(meeting, payload)
    patch organisation_project_meeting_path(organisation, project, meeting),
          params: { meeting: { title: meeting.title, occurred_at: meeting.occurred_at, participants: payload } }
    expect(response).to have_http_status(:found)
  end

  def rows_of(meeting)
    meeting.meeting_participants.reload.map { |row| [row.id, row.display_name, row.person_id] }
  end

  describe 'the options' do
    it 'offers a contact of the directory, with its company' do
      sign_in writer('view_people')

      node = option(new_form, "person:#{contact.id}")
      expect(node).to be_present
      expect(node.text.strip).to eq('Jonas Weber')
      expect(node['data-html']).to include('Hostwerk GmbH')
    end

    it 'names a contact with the line the people list shows under it' do
      buyer = create(:person, organisation: organisation, name: 'Mara Kühn', function: 'Einkauf', company: 'Hostwerk GmbH')
      sign_in writer('view_people')

      node = option(new_form, "person:#{buyer.id}")
      expect(node).to be_present
      expect(node['data-html']).to include('Einkauf · Hostwerk GmbH')
    end

    it 'offers a contact once on a new form after an earlier meeting linked it' do
      earlier = create(:meeting, organisation: organisation, project: project, title: 'Kickoff')
      create(:meeting_participant, meeting: earlier, display_name: 'Jonas Weber', person: contact)
      sign_in writer('view_people')

      select = new_form
      expect(option(select, "person:#{contact.id}")).to be_present
      expect(select.css('option').count { |node| node.text.strip == 'Jonas Weber' }).to eq(1)
    end

    it 'keeps a participant of the meeting under its own name beside a contact of that name' do
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      create(:meeting_participant, meeting: meeting, display_name: 'Jonas Weber')
      sign_in writer('view_people')

      select = edit_form(meeting)
      expect(option(select, 'Jonas Weber')&.[]('selected')).to be_present
      expect(option(select, "person:#{contact.id}")).to be_present
      expect(option(select, "person:#{contact.id}")['selected']).to be_nil
    end

    it 'shows a linked participant under the spelling of the meeting, and a save keeps it' do
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      linked = create(:meeting_participant, meeting: meeting, display_name: 'J. Weber', person: contact)
      sign_in writer('view_people')

      select = edit_form(meeting)
      node = option(select, "person:#{contact.id}")
      expect(node.text.strip).to eq('J. Weber')
      expect(node['selected']).to be_present

      update_meeting(meeting, selection_payload(select))
      expect(rows_of(meeting)).to eq([[linked.id, 'J. Weber', contact.id]])
    end

    it 'offers no contact to a writer without the people right' do
      sign_in writer

      select = new_form
      expect(select.css('option[value^="user:"]')).not_to be_empty
      expect(person_values(select)).to be_empty
    end

    it 'offers a member as a member, never as the person row of the member' do
      colleague = member_with(role_with, first_name: 'Carla')
      create(:project_permission, user: colleague, project: project, meetings_access: :read_only)
      row = create(:person, organisation: organisation, name: 'Carla Beispiel', user: colleague)
      sign_in admin

      select = new_form
      expect(option(select, "user:#{colleague.id}")).to be_present
      expect(option(select, "person:#{row.id}")).to be_nil
      expect(option(select, "person:#{contact.id}")).to be_present
    end

    it 'shows a linked participant as the selected contact, and its name once' do
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      create(:meeting_participant, meeting: meeting, display_name: 'Jonas Weber', person: contact)
      # The same name, unlinked, in another meeting: a suggestion of the field.
      other = create(:meeting, organisation: organisation, project: project, title: 'Kickoff')
      create(:meeting_participant, meeting: other, display_name: 'Jonas Weber')
      sign_in writer('view_people')

      select = edit_form(meeting)
      expect(option(select, "person:#{contact.id}")&.[]('selected')).to be_present
      expect(select.css('option').count { |node| node.text.strip == 'Jonas Weber' }).to eq(1)
    end

    it 'shows a linked participant as its plain name to a writer without the people right' do
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      create(:meeting_participant, meeting: meeting, display_name: 'Jonas Weber', person: contact)
      sign_in writer

      select = edit_form(meeting)
      expect(option(select, 'Jonas Weber')&.[]('selected')).to be_present
      expect(person_values(select)).to be_empty
    end
  end

  describe 'saving' do
    it 'links a picked contact' do
      sign_in writer('view_people')

      rows = create_meeting({ display_name: 'Jonas Weber', person_id: contact.id })
      expect(rows.map { |row| [row.display_name, row.person_id, row.user_id] })
        .to eq([['Jonas Weber', contact.id, nil]])
    end

    it 'links a contact picked while editing' do
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      named = create(:meeting_participant, meeting: meeting, display_name: 'Jonas Weber')
      sign_in writer('view_people')

      update_meeting(meeting, participants_payload({ display_name: 'Jonas Weber', person_id: contact.id }))
      expect(rows_of(meeting)).to eq([[named.id, 'Jonas Weber', contact.id]])
    end

    # Two participants of one contact (Meetings::Intake can write them): the
    # form offers the contact once, so the second stands as its plain name and
    # keeps its row and its link on a save of what the form selected.
    it 'keeps two participants linked to one contact when the edit form is saved' do
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      first = create(:meeting_participant, meeting: meeting, display_name: 'Jonas Weber', person: contact)
      second = create(:meeting_participant, meeting: meeting, display_name: 'J. Weber', person: contact)
      sign_in writer('view_people')

      select = edit_form(meeting)
      expect(select.css('option[selected]').map { |node| node.text.strip })
        .to contain_exactly('Jonas Weber', 'J. Weber')

      update_meeting(meeting, selection_payload(select))
      expect(rows_of(meeting)).to contain_exactly([first.id, 'Jonas Weber', contact.id],
                                                  [second.id, 'J. Weber', contact.id])
    end

    # The row is linked to the person row of an active member, which the field
    # shows as its plain name. A contact of the same name (an older twin row)
    # picked in its place must not replace that link: the dialog refuses it
    # too (Meetings::AccountParticipants).
    it 'never replaces the link of a row the field shows as its plain name' do
      colleague = member_with(role_with, first_name: 'Carla')
      account_row = create(:person, organisation: organisation, name: 'Carla Beispiel', user: colleague)
      twin = create(:person, organisation: organisation, name: 'Carla Beispiel')
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      linked = create(:meeting_participant, meeting: meeting, display_name: 'Carla Beispiel', person: account_row)
      sign_in writer('view_people')

      select = edit_form(meeting)
      expect(option(select, 'Carla Beispiel')&.[]('selected')).to be_present
      expect(option(select, "person:#{twin.id}")).to be_present

      update_meeting(meeting, participants_payload({ display_name: 'Carla Beispiel', person_id: twin.id }))
      expect(rows_of(meeting)).to eq([[linked.id, 'Carla Beispiel', account_row.id]])
    end

    it 'neither offers nor links the person row of a member the writer cannot see' do
      elsewhere = create(:project, organisation: organisation, name: 'Elsewhere')
      hidden = member_with(role_with, first_name: 'Hanna')
      create(:project_permission, user: hidden, project: elsewhere, meetings_access: :read_write)
      row = create(:person, organisation: organisation, name: 'Hanna Beispiel', user: hidden)
      sign_in writer('view_people')

      select = new_form
      expect(option(select, "person:#{contact.id}")).to be_present
      expect(option(select, "person:#{row.id}")).to be_nil
      expect(option(select, "user:#{hidden.id}")).to be_nil

      rows = create_meeting({ display_name: 'Hanna Beispiel', person_id: row.id })
      expect(rows.map { |r| [r.display_name, r.user_id, r.person_id] }).to eq([['Hanna Beispiel', nil, nil]])
    end

    it 'links a contact to one row of a save only' do
      sign_in writer('view_people')

      rows = create_meeting({ display_name: 'Jonas Weber', person_id: contact.id },
                            { display_name: 'J. Weber', person_id: contact.id })
      expect(rows.map { |row| [row.display_name, row.person_id] })
        .to contain_exactly(['Jonas Weber', contact.id], ['J. Weber', nil])
    end

    it 'saves the plain name for a writer without the people right' do
      sign_in writer

      rows = create_meeting({ display_name: 'Jonas Weber', person_id: contact.id })
      expect(rows.map { |row| [row.display_name, row.person_id] }).to eq([['Jonas Weber', nil]])
    end

    it 'saves the plain name for a person of another organisation' do
      other = create(:organisation)
      foreign = ActsAsTenant.with_tenant(other) { create(:person, organisation: other, name: 'Fremde Person') }
      expect(foreign.organisation_id).to eq(other.id)
      sign_in writer('view_people')

      rows = create_meeting({ display_name: 'Fremde Person', person_id: foreign.id })
      expect(rows.map { |row| [row.display_name, row.person_id] }).to eq([['Fremde Person', nil]])
    end

    it 'saves the plain name for a value that is no id' do
      sign_in writer('view_people')

      rows = create_meeting({ display_name: 'Jonas Weber', person_id: "#{contact.id}' OR 1=1" })
      expect(rows.map { |row| [row.display_name, row.person_id] }).to eq([['Jonas Weber', nil]])
    end

    it 'saves the person row of an active member as that member' do
      colleague = member_with(role_with, first_name: 'Carla')
      row = create(:person, organisation: organisation, name: 'Carla Beispiel', user: colleague)
      sign_in admin

      rows = create_meeting({ display_name: 'Carla Beispiel', person_id: row.id })
      expect(rows.map { |r| [r.user_id, r.person_id] }).to eq([[colleague.id, nil]])
    end

    it 'keeps the link when a writer without the people right saves the plain name' do
      meeting = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      linked = create(:meeting_participant, meeting: meeting, display_name: 'Jonas Weber', person: contact)
      sign_in writer

      patch organisation_project_meeting_path(organisation, project, meeting),
            params: { meeting: { title: 'Retro', occurred_at: meeting.occurred_at,
                                 participants: participants_payload({ display_name: 'Jonas Weber' }) } }
      expect(response).to have_http_status(:found)
      expect(linked.reload.person_id).to eq(contact.id)
    end
  end
end
