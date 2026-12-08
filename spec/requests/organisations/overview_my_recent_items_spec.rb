# frozen_string_literal: true

require 'rails_helper'

# The overview widget "Zuletzt bearbeitet" (Overview::RecentItems,
# Overview::MyRecentItemsComponent), on the page: the tickets, notes, documents and meetings the
# reader last worked on themselves, newest first and each once, and what never reaches the list:
# the work of others, a thing in a project the reader has left, a thing of an area the reader
# lost, and a thing that is gone.
RSpec.describe 'Overview widget "Zuletzt bearbeitet"', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:colleague) { create(:user) }
  let(:project) { new_project('Projekt Alpha') }
  let(:left_project) { new_project('Projekt Verlassen') }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause do
      make_token_owner_a_member(reader, organisation, projects: [project])
      make_token_owner_a_member(colleague, organisation, projects: [project, left_project])
      grant(notes: 'read_write', documents: 'read_write', meetings: 'read_write')
      store_widget
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def new_project(name)
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: name) }
  end

  # The widget alone on the page.
  def store_widget(limit: nil)
    OverviewConfiguration.where(user: reader, organisation: organisation).delete_all
    widget = { 'key' => 'my_recent_items', 'limit' => limit }.compact
    create(:overview_configuration, user: reader, organisation: organisation, layout: [{ 'widgets' => [widget] }])
  end

  def grant(in_project: project, **areas)
    Prosopite.pause do
      ProjectPermission.find_by!(user: reader, project: in_project).update!(areas.transform_keys { |area| "#{area}_access" })
    end
  end

  def activity(on:, by: reader, at: 1.hour.ago, action: 'updated', **attributes)
    Prosopite.pause do
      key = "#{on.class.name.underscore}.#{action}"
      create(:activity, actor: by, organisation: organisation, trackable: on, action: action, key: key,
                        created_at: at, **attributes)
    end
  end

  # A ticket somebody else created; the reader worked on it only where an example says so.
  def ticket(title, in_project: project)
    Prosopite.pause { create(:ticket, project: in_project, organisation: organisation, creator: colleague, title: title) }
  end

  def worked_on_ticket(title, at: 1.hour.ago, in_project: project)
    ticket(title, in_project: in_project).tap { |made| activity(on: made, at: at) }
  end

  def note(title, in_project: project)
    Prosopite.pause { create(:note, project: in_project, organisation: organisation, creator: colleague, title: title) }
  end

  def wrote_note(title, at: 1.hour.ago, in_project: project)
    note(title, in_project: in_project).tap do |made|
      Prosopite.pause do
        attributes = NoteVersion.snapshot_attributes(html: "<p>#{title}</p>", markdown: title, author: reader)
        NoteVersion.create!(note: made, organisation: organisation, created_at: at, **attributes)
      end
    end
  end

  def uploaded_document(title, at: 1.hour.ago, by: reader, in_project: project)
    Prosopite.pause do
      made = create(:document, project: in_project, organisation: organisation, creator: colleague)
      version = create(:document_version, document: made, organisation: organisation, user: by, title: title)
      version.update_columns(created_at: at)
      made.update_columns(current_version_id: version.id)
      made
    end
  end

  def created_meeting(title, at: 1.hour.ago, by: reader, in_project: project)
    Prosopite.pause do
      made = create(:meeting, project: in_project, organisation: organisation, creator: by, title: title)
      activity(on: in_project, by: by, at: at, action: 'meeting_created', secondary: made)
      made
    end
  end

  def widget
    sign_in reader
    get organisation_root_path(organisation)
    expect(response).to have_http_status(:ok)

    Nokogiri::HTML(response.body).at_css('[data-overview-my-recent-items]') || raise('no widget on the page')
  end

  def items(of = widget)
    of.css('[data-recent-item]').map { |row| row['data-recent-item'] }
  end

  def key(record)
    "#{record.class.name.underscore}-#{record.id}"
  end

  def empty_line
    I18n.t('overview.my_recent_items.empty')
  end

  describe 'what I worked on' do
    it 'lists tickets, notes, documents and meetings, the newest first, each leading to its page' do
      meeting = created_meeting('Abstimmung', at: 4.hours.ago)
      document = uploaded_document('Vertrag', at: 3.hours.ago)
      note = wrote_note('Protokoll', at: 2.hours.ago)
      ticket = worked_on_ticket('Angebot', at: 1.hour.ago)

      shown = widget

      expect(items(shown)).to eq([key(ticket), key(note), key(document), key(meeting)])
      expect(shown.css('[data-recent-item] a').pluck('href')).to eq(
        [organisation_project_ticket_path(organisation, project, ticket),
         organisation_project_note_path(organisation, project, note),
         organisation_project_document_path(organisation, project, document),
         organisation_project_meeting_path(organisation, project, meeting)]
      )
      text = shown.text.squish
      expect(text).to include('Angebot', 'Protokoll', 'Vertrag', 'Abstimmung', 'Projekt Alpha')
      # The kind is said in words for a screen reader; the icon alone says it to nobody.
      expect(shown.css('[data-recent-item] .sr-only').map { |node| node.text.strip }).to eq(
        %w[ticket note document meeting].map { |kind| "#{I18n.t("overview.my_recent_items.kind_#{kind}")}:" }
      )
    end

    it 'lists a thing once, at the moment I last worked on it' do
      first = worked_on_ticket('Zweimal angefasst', at: 5.hours.ago)
      second = worked_on_ticket('Dazwischen', at: 3.hours.ago)
      activity(on: first, at: 1.hour.ago, action: 'post_added')

      expect(items).to eq([key(first), key(second)])
    end

    it 'lists a note I created without writing a text, and one I only wrote in' do
      created = note('Nur angelegt')
      activity(on: project, at: 2.hours.ago, action: 'note_created', secondary: created)
      written = wrote_note('Nur geschrieben', at: 1.hour.ago)

      expect(items).to eq([key(written), key(created)])
    end

    it 'takes the later of creating and writing for one note' do
      early = wrote_note('Früh geschrieben', at: 6.hours.ago)
      late = wrote_note('Angelegt, dann weitergeschrieben', at: 5.hours.ago)
      activity(on: project, at: 7.hours.ago, action: 'note_created', secondary: late)
      activity(on: project, at: 1.hour.ago, action: 'note_created', secondary: early)
      between = worked_on_ticket('Dazwischen', at: 3.hours.ago)

      expect(items).to eq([key(early), key(between), key(late)])
    end

    it 'names a document without a title in words' do
      Prosopite.pause do
        untitled = create(:document, project: project, organisation: organisation, creator: reader)
        activity(on: project, action: 'document_created', secondary: untitled)
      end

      expect(widget.text).to include(I18n.t('overview.my_recent_items.untitled'))
    end

    it 'is cut at the limit, and follows the limit set in the editor' do
      7.times { |index| worked_on_ticket("Ticket #{index}", at: (index + 1).hours.ago) }

      expect(widget.css('[data-recent-item] a span.text-sm').map { |node| node.text.strip }).to eq(
        (0...Dashboards::LayoutEngine::DEFAULT_ITEM_LIMIT).map { |index| "Ticket #{index}" }
      )

      Prosopite.pause { store_widget(limit: 10) }
      expect(items.size).to eq(7)
    end

    it 'is one quiet line for a person who has not worked on anything yet' do
      expect(widget.text.squish).to eq("#{I18n.t('overview.widgets.my_recent_items')} #{empty_line}")
    end
  end

  describe 'what is not mine' do
    it 'is the work of others: their changes, their versions, the meetings they created' do
      activity(on: ticket('Von der Kollegin bearbeitet'), by: colleague)
      uploaded_document('Von der Kollegin hochgeladen', by: colleague)
      created_meeting('Von der Kollegin angelegt', by: colleague)
      note('Von der Kollegin geschrieben')

      expect(widget.text).to include(empty_line)
    end

    it 'is a ticket I changed in a bulk run with others' do
      activity(on: ticket('Im Stapel geändert'), parameters: { 'bulk_run_member' => true })
      mine = worked_on_ticket('Einzeln geändert')

      expect(items).to eq([key(mine)])
    end

    it 'is my work in another organisation' do
      elsewhere = create(:organisation)
      Prosopite.pause do
        ActsAsTenant.with_tenant(elsewhere) do
          foreign_project = create(:project, organisation: elsewhere, name: 'Projekt Woanders')
          make_token_owner_a_member(reader, elsewhere, projects: [foreign_project])
          foreign = create(:ticket, project: foreign_project, organisation: elsewhere, creator: reader, title: 'Woanders')
          create(:activity, actor: reader, organisation: elsewhere, trackable: foreign, action: 'updated',
                            key: 'ticket.updated')
        end
      end

      text = widget.text

      expect(text).to include(empty_line)
      expect(text).not_to include('Woanders')
    end
  end

  describe 'what I may no longer read' do
    it 'is a thing in a project I have left, whatever I did there' do
      Prosopite.pause { make_token_owner_a_member(reader, organisation, projects: [left_project]) }
      grant(in_project: left_project, notes: 'read_write', documents: 'read_write', meetings: 'read_write')
      worked_on_ticket('Ticket im verlassenen Projekt', in_project: left_project)
      wrote_note('Notiz im verlassenen Projekt', in_project: left_project)
      uploaded_document('Dokument im verlassenen Projekt', in_project: left_project)
      created_meeting('Meeting im verlassenen Projekt', in_project: left_project)
      mine = worked_on_ticket('Ticket hier', at: 2.hours.ago)
      Prosopite.pause { ProjectPermission.where(user: reader, project: left_project).delete_all }

      shown = widget

      expect(items(shown)).to eq([key(mine)])
      expect(shown.text).not_to include('verlassenen', 'Projekt Verlassen')
    end

    it 'is a thing of an area I lost in its project' do
      wrote_note('Notiz ohne Recht')
      uploaded_document('Dokument ohne Recht')
      created_meeting('Meeting ohne Recht')
      mine = worked_on_ticket('Ticket mit Recht', at: 2.hours.ago)
      grant(notes: 'no_access', documents: 'no_access', meetings: 'no_access')

      shown = widget

      expect(items(shown)).to eq([key(mine)])
      expect(shown.text).not_to include('ohne Recht')
    end

    it 'is a ticket of a project where I lost the ticket area and kept another' do
      worked_on_ticket('Ticket ohne Recht')
      mine = wrote_note('Notiz mit Recht', at: 2.hours.ago)
      grant(tickets: 'no_access')

      expect(items).to eq([key(mine)])
    end

    it 'is a thing in an archived project' do
      worked_on_ticket('Im archivierten Projekt')
      Prosopite.pause { project.update_columns(archived_at: Time.current) }

      expect(widget.text).to include(empty_line)
    end

    # An account admin still opens an archived project; the overview is about the running ones.
    it 'is a thing in an archived project, for an account admin either' do
      Prosopite.pause { setup_admin_role(reader, organisation) }
      worked_on_ticket('Im archivierten Projekt')
      wrote_note('Notiz im archivierten Projekt')
      Prosopite.pause { project.update_columns(archived_at: Time.current) }

      expect(widget.text).to include(empty_line)
    end

    it 'is a thing that is gone' do
      gone = worked_on_ticket('Gelöscht')
      mine = worked_on_ticket('Noch da', at: 2.hours.ago)
      Prosopite.pause { Ticket.where(id: gone.id).delete_all }

      expect(items).to eq([key(mine)])
    end

    it 'does not empty the list: readable things behind unreadable ones move up' do
      Prosopite.pause { make_token_owner_a_member(reader, organisation, projects: [left_project]) }
      6.times { |index| worked_on_ticket("Verlassen #{index}", at: (index + 1).minutes.ago, in_project: left_project) }
      5.times { |index| worked_on_ticket("Hier #{index}", at: (index + 1).hours.ago) }
      Prosopite.pause { ProjectPermission.where(user: reader, project: left_project).delete_all }

      expect(widget.css('[data-recent-item] a span.text-sm').map { |node| node.text.strip }).to eq(
        (0...5).map { |index| "Hier #{index}" }
      )
    end
  end

  describe 'the queries' do
    def statements
      sign_in reader
      capture_sql { get organisation_root_path(organisation) }.size
    end

    it 'are as many for a full list of every kind as for one ticket' do
      Prosopite.pause { store_widget(limit: 10) }
      worked_on_ticket('Eins')
      wrote_note('Eine Notiz')
      uploaded_document('Ein Dokument')
      created_meeting('Ein Meeting')
      statements # the first page of a session asks more than the ones after it
      few = statements

      3.times do |index|
        worked_on_ticket("Ticket #{index}")
        wrote_note("Notiz #{index}")
        uploaded_document("Dokument #{index}")
        created_meeting("Meeting #{index}")
      end

      expect(statements).to eq(few)
    end
  end
end
