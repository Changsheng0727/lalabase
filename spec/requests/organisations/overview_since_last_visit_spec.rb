# frozen_string_literal: true

require 'rails_helper'

# The overview widget "Seit dem letzten Besuch" (Overview::SinceLastVisit, Overview::LastVisit,
# Overview::SinceLastVisitComponent), on the page: what it counts per project, from when, and what
# never reaches a count: a private comment the reader may not read, a kind in a project where the
# reader lacks its area, a project the reader may not open, and the reader's own work.
RSpec.describe 'Overview widget "Seit dem letzten Besuch"', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:colleague) { create(:user) }
  let(:third) { create(:user) }
  let(:project) { new_project('Projekt Alpha') }
  let(:closed_project) { new_project('Projekt Geschlossen') }
  # The reader last looked three days ago and was away since.
  let(:since) { 3.days.ago.change(usec: 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause do
      make_token_owner_a_member(reader, organisation, projects: [project])
      make_token_owner_a_member(colleague, organisation, projects: [project, closed_project])
      make_token_owner_a_member(third, organisation, projects: [project])
      store_widget
      last_looked(since)
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def new_project(name)
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: name) }
  end

  # The widget alone on the page: what an example reads is this widget's and nothing else's.
  def store_widget(limit: nil)
    OverviewConfiguration.where(user: reader, organisation: organisation).delete_all
    widget = { 'key' => 'since_last_visit', 'limit' => limit }.compact
    create(:overview_configuration, user: reader, organisation: organisation, layout: [{ 'widgets' => [widget] }])
  end

  # `shown_since` is the moment the widget counts from; the last view is recent, so the visit of
  # the example moves nothing.
  def last_looked(at)
    stamps = { 'shown_since' => at.iso8601, 'last_view' => 1.hour.ago.iso8601 }
    reader.update_columns(preferences: reader.preferences.merge('overview_visits' => { organisation.id => stamps }))
  end

  def grant(user, in_project, **areas)
    Prosopite.pause do
      ProjectPermission.find_by!(user: user, project: in_project).update!(areas.transform_keys { |area| "#{area}_access" })
    end
  end

  def ticket(title, by: colleague, at: 1.day.ago, in_project: project, status: nil)
    Prosopite.pause do
      created = create(:ticket, project: in_project, organisation: organisation, creator: by, title: title)
      attributes = status ? created.custom_attributes.merge('status' => status) : created.custom_attributes
      created.update_columns(created_at: at, updated_at: at, custom_attributes: attributes)
      created
    end
  end

  def comment(on:, by: colleague, at: 1.day.ago, **attributes)
    Prosopite.pause do
      create(:post, ticket: on, user: by, organisation: organisation, **attributes).tap do |post|
        post.update_columns(created_at: at)
      end
    end
  end

  def note(by: colleague, at: 1.day.ago, in_project: project)
    Prosopite.pause do
      create(:note, project: in_project, organisation: organisation, creator: by).tap { |made| made.update_columns(created_at: at) }
    end
  end

  def document(by: colleague, at: 1.day.ago, in_project: project)
    Prosopite.pause do
      create(:document, project: in_project, organisation: organisation, creator: by).tap { |made| made.update_columns(created_at: at) }
    end
  end

  def meeting(by: colleague, at: 1.day.ago, in_project: project)
    Prosopite.pause do
      create(:meeting, project: in_project, organisation: organisation, creator: by).tap { |made| made.update_columns(created_at: at) }
    end
  end

  def done_values(in_project, *values)
    Prosopite.pause do
      options = values.map { |value| { 'value' => value, 'system_functions' => ['is_closed'] } }
      create(:ticket_attribute_definition, :select, project: in_project, name: 'status',
                                                    options: { 'allowed_values' => options + [{ 'value' => 'offen' }] })
    end
  end

  def status_set(on:, to:, by: colleague, at: 1.day.ago, **parameters)
    Prosopite.pause do
      create(:activity, :status_changed, actor: by, organisation: organisation, trackable: on, created_at: at,
                                         parameters: { 'from_status' => 'offen', 'to_status' => to }.merge(parameters))
    end
  end

  def widget
    sign_in reader
    get organisation_root_path(organisation)
    expect(response).to have_http_status(:ok)

    Nokogiri::HTML(response.body).at_css('[data-overview-since-last-visit]') || raise('no widget on the page')
  end

  def row_of(in_project, on: widget)
    on.at_css("[data-project-row='#{in_project.id}']")
  end

  # kind => the words of its count in the row, as the page says them.
  def counts_in(row)
    row.css('[data-kind]').to_h { |node| [node['data-kind'], node.text.strip] }
  end

  def words(kind, count)
    I18n.t("overview.since_last_visit.#{kind}", count: count)
  end

  def empty_line
    I18n.t('overview.since_last_visit.empty')
  end

  describe 'what it counts' do
    before { grant(reader, project, notes: 'read_only', documents: 'read_only', meetings: 'read_only') }

    it 'counts per project what others made since, each kind in words, and leads to the activities' do
      done_values(project, 'erledigt')
      first = ticket('Neu von der Kollegin')
      ticket('Auch neu')
      closed = ticket('Schon lange da', at: 10.days.ago, status: 'erledigt')
      status_set(on: closed, to: 'erledigt')
      comment(on: first)
      comment(on: first)
      comment(on: closed)
      note
      document
      meeting

      row = row_of(project)

      expect(counts_in(row)).to eq(
        'new_tickets' => words('new_tickets', 2), 'done_tickets' => words('done_tickets', 1),
        'comments' => words('comments', 3), 'notes' => words('notes', 1),
        'documents' => words('documents', 1), 'meetings' => words('meetings', 1)
      )
      expect(row.text).to include('Projekt Alpha')
      expect(row.at_css('a')['href']).to eq(organisation_project_activities_path(organisation, project))
    end

    it 'leaves out the reader\'s own work and everything before the moment it counts from' do
      mine = ticket('Von mir', by: reader)
      comment(on: mine, by: reader)
      note(by: reader)
      document(by: reader)
      meeting(by: reader)
      old = ticket('Vor dem Stichtag', at: since - 1.minute)
      comment(on: old, at: since - 1.minute)
      note(at: since - 1.minute)

      expect(widget.text).to include(empty_line)
    end

    it 'counts a row made in the very second it counts from' do
      ticket('Genau dann', at: since)

      expect(counts_in(row_of(project))).to eq('new_tickets' => words('new_tickets', 1))
    end

    it 'counts a comment without an author as somebody else\'s' do
      about = ticket('Alt', at: 10.days.ago)
      Prosopite.pause { comment(on: about).update_columns(user_id: nil) }

      expect(counts_in(row_of(project))).to eq('comments' => words('comments', 1))
    end

    it 'names the kinds that have something only, and no project without news' do
      quiet = new_project('Projekt Still')
      Prosopite.pause { make_token_owner_a_member(reader, organisation, projects: [quiet]) }
      note

      page = widget

      expect(counts_in(row_of(project, on: page))).to eq('notes' => words('notes', 1))
      expect(page.text).not_to include('Projekt Still')
    end

    it 'puts the project with the most news first, then by name' do
      busy = new_project('Projekt Zeta')
      calm = new_project('Projekt Beta')
      Prosopite.pause { make_token_owner_a_member(reader, organisation, projects: [busy, calm]) }
      ticket('A', in_project: busy)
      ticket('B', in_project: busy)
      ticket('C', in_project: calm)
      ticket('D')

      names = widget.css('[data-project-row]').map { |row| row.at_css('a span').text.strip }

      expect(names).to eq(['Projekt Zeta', 'Projekt Alpha', 'Projekt Beta'])
    end

    it 'cuts the list at the limit and says how many projects more have news' do
      Prosopite.pause do
        store_widget(limit: 5)
        6.times do |index|
          extra = new_project("Projekt Extra #{index}")
          make_token_owner_a_member(reader, organisation, projects: [extra])
          ticket("Neu #{index}", in_project: extra)
        end
      end
      ticket('Neu')

      page = widget

      expect(page.css('[data-project-row]').size).to eq(5)
      expect(page.at_css('[data-since-more]').text.strip).to eq(I18n.t('overview.since_last_visit.more', count: 2))
    end
  end

  describe 'a ticket that was done' do
    before { done_values(project, 'erledigt', 'abgelehnt') }

    it 'counts by the status values of its own project' do
      other = new_project('Projekt Beta')
      Prosopite.pause { make_token_owner_a_member(reader, organisation, projects: [other]) }
      # "review" closes a ticket in the other project and means nothing in this one.
      done_values(other, 'review')
      here = ticket('Hier in Prüfung', at: 10.days.ago, status: 'review')
      there = ticket('Dort abgeschlossen', at: 10.days.ago, status: 'review', in_project: other)
      status_set(on: here, to: 'review')
      status_set(on: there, to: 'review')

      page = widget

      expect(row_of(project, on: page)).to be_nil
      expect(counts_in(row_of(other, on: page))).to eq('done_tickets' => words('done_tickets', 1))
    end

    it 'counts a ticket once, however often its status was set' do
      closed = ticket('Zweimal geschlossen', at: 10.days.ago, status: 'erledigt')
      status_set(on: closed, to: 'erledigt', at: 2.days.ago)
      status_set(on: closed, to: 'erledigt', at: 1.day.ago)

      expect(counts_in(row_of(project))).to eq('done_tickets' => words('done_tickets', 1))
    end

    it 'compares the status without regard to case, as the ticket lists do' do
      closed = ticket('Gross geschrieben', at: 10.days.ago, status: 'Erledigt')
      status_set(on: closed, to: 'erledigt')

      expect(counts_in(row_of(project))).to eq('done_tickets' => words('done_tickets', 1))
    end

    it 'does not count a ticket that was opened again since' do
      reopened = ticket('Wieder offen', at: 10.days.ago, status: 'offen')
      status_set(on: reopened, to: 'erledigt', at: 2.days.ago)

      expect(widget.text).to include(empty_line)
    end

    it 'does not count a ticket that was done before the moment it counts from' do
      closed = ticket('Lange erledigt', at: 10.days.ago, status: 'erledigt')
      status_set(on: closed, to: 'erledigt', at: since - 1.minute)
      # Another status was set since, and is not the one the ticket has now.
      status_set(on: closed, to: 'abgelehnt', at: 1.day.ago)

      expect(widget.text).to include(empty_line)
    end

    it 'does not count a ticket the reader set to done themselves' do
      closed = ticket('Selbst erledigt', at: 10.days.ago, status: 'erledigt')
      status_set(on: closed, to: 'erledigt', by: reader)

      expect(widget.text).to include(empty_line)
    end

    it 'does not count a ticket the reader set to done last, after somebody else had' do
      closed = ticket('Zuletzt selbst erledigt', at: 10.days.ago, status: 'erledigt')
      status_set(on: closed, to: 'erledigt', at: 2.days.ago)
      status_set(on: closed, to: 'offen', by: reader, at: 36.hours.ago)
      status_set(on: closed, to: 'erledigt', by: reader, at: 1.day.ago)

      expect(widget.text).to include(empty_line)
    end

    it 'counts a ticket somebody else set to done last, after the reader had' do
      closed = ticket('Zuletzt von der Kollegin erledigt', at: 10.days.ago, status: 'erledigt')
      status_set(on: closed, to: 'erledigt', by: reader, at: 2.days.ago)
      status_set(on: closed, to: 'offen', at: 36.hours.ago)
      status_set(on: closed, to: 'erledigt', at: 1.day.ago)

      expect(counts_in(row_of(project))).to eq('done_tickets' => words('done_tickets', 1))
    end

    it 'leaves out the tickets of a bulk run, as every feed does' do
      closed = ticket('Im Stapel erledigt', at: 10.days.ago, status: 'erledigt')
      status_set(on: closed, to: 'erledigt', 'bulk_run_member' => true)

      expect(widget.text).to include(empty_line)
    end

    it 'counts nothing as done in a project without a done status' do
      plain = new_project('Projekt Ohne Status')
      Prosopite.pause { make_token_owner_a_member(reader, organisation, projects: [plain]) }
      open = ticket('Sieht nur so aus', at: 10.days.ago, status: 'erledigt', in_project: plain)
      status_set(on: open, to: 'erledigt')

      expect(widget.text).to include(empty_line)
    end
  end

  describe 'a private comment' do
    let(:about) { ticket('Mit privaten Kommentaren', at: 10.days.ago) }

    it 'is in no count for a reader it is not addressed to' do
      comment(on: about, is_private: true, visible_to_user: third)

      page = widget

      expect(page.text).to include(empty_line)
      expect(page.text).not_to include('Projekt Alpha')
    end

    it 'does not raise the count beside a public one' do
      comment(on: about)
      comment(on: about, is_private: true, visible_to_user: third)
      comment(on: about, by: third, is_private: true, visible_to_user: colleague)

      expect(counts_in(row_of(project))).to eq('comments' => words('comments', 1))
    end

    it 'counts for the reader it is addressed to' do
      comment(on: about, is_private: true, visible_to_user: reader)

      expect(counts_in(row_of(project))).to eq('comments' => words('comments', 1))
    end

    it 'counts for an account admin, who may read it' do
      Prosopite.pause { setup_admin_role(reader, organisation) }
      comment(on: about, is_private: true, visible_to_user: third)

      expect(counts_in(row_of(project))).to eq('comments' => words('comments', 1))
    end
  end

  describe 'an area the reader lacks' do
    it 'is in no count: notes, documents and meetings of a project where the reader reads tickets only' do
      note
      document
      meeting

      page = widget

      expect(page.text).to include(empty_line)
      expect(page.text).not_to include('Projekt Alpha')
    end

    it 'counts each kind by its own area, project by project' do
      other = new_project('Projekt Beta')
      Prosopite.pause { make_token_owner_a_member(reader, organisation, projects: [other], area: :notes, access: 'read_only') }
      grant(reader, project, meetings: 'read_only')
      note
      meeting
      ticket('Neu hier')
      note(in_project: other)
      meeting(in_project: other)
      about = ticket('Neu dort', in_project: other)
      comment(on: about)

      page = widget

      expect(counts_in(row_of(project, on: page))).to eq('new_tickets' => words('new_tickets', 1),
                                                         'meetings' => words('meetings', 1))
      # No ticket area there: neither the ticket nor the comment on it.
      expect(counts_in(row_of(other, on: page))).to eq('notes' => words('notes', 1))
    end

    it 'counts no comment on a ticket of a project where the reader lost the ticket area' do
      about = ticket('Kommentiert', at: 10.days.ago)
      comment(on: about)
      grant(reader, project, tickets: 'no_access', notes: 'read_only')

      expect(widget.text).to include(empty_line)
    end
  end

  describe 'a project the reader may not open' do
    it 'has no row and no name, whatever happened in it' do
      done_values(closed_project, 'erledigt')
      about = ticket('Im geschlossenen Projekt', in_project: closed_project, status: 'erledigt')
      status_set(on: about, to: 'erledigt')
      comment(on: about)
      note(in_project: closed_project)
      document(in_project: closed_project)
      meeting(in_project: closed_project)

      page = widget

      expect(page.text).to include(empty_line)
      expect(page.text).not_to include('Projekt Geschlossen')
    end

    it 'has none when it is archived' do
      ticket('Im archivierten Projekt')
      Prosopite.pause { project.update_columns(archived_at: Time.current) }

      expect(widget.text).not_to include('Projekt Alpha')
    end

    # An account admin still opens an archived project; the overview is about the running ones.
    it 'has none when it is archived, for an account admin either' do
      Prosopite.pause { setup_admin_role(reader, organisation) }
      ticket('Im archivierten Projekt')
      Prosopite.pause { project.update_columns(archived_at: Time.current) }

      expect(widget.text).not_to include('Projekt Alpha')
    end
  end

  describe 'the moment it counts from' do
    it 'is named in the header, in the reader\'s own time zone' do
      Prosopite.pause { reader.update_columns(timezone: 'Asia/Tokyo') }

      expect(widget.at_css('h2').text.squish).to eq(
        "#{I18n.t('overview.widgets.since_last_visit')} · " \
        "#{I18n.t('overview.since_last_visit.since', time: I18n.l(since.in_time_zone('Asia/Tokyo'), format: :short))}"
      )
    end

    it 'moves to the last look when the reader was away since, and that visit is noted' do
      last_look = 20.hours.ago.change(usec: 0)
      Prosopite.pause do
        stamps = { 'shown_since' => since.iso8601, 'last_view' => last_look.iso8601 }
        reader.update_columns(preferences: reader.preferences.merge('overview_visits' => { organisation.id => stamps }))
      end
      ticket('Vor dem letzten Blick', at: last_look - 1.hour)
      ticket('Nach dem letzten Blick', at: last_look + 1.hour)

      expect(counts_in(row_of(project))).to eq('new_tickets' => words('new_tickets', 1))
      stored = reader.reload.preference_store.overview_visit(organisation)
      expect(stored['shown_since']).to eq(last_look.iso8601)
      expect(Time.zone.iso8601(stored['last_view'])).to be_within(1.minute).of(Time.current)
    end

    it 'is the daily cutoff of the overview on a first visit, which is noted' do
      Prosopite.pause { reader.update_columns(preferences: reader.preferences.except('overview_visits')) }
      cutoff = Dashboard::DailyBriefing.new(user: reader, organisation: organisation).cutoff_time
      ticket('Vor dem Stichtag', at: cutoff - 1.minute)
      ticket('Nach dem Stichtag', at: cutoff + 1.second)

      expect(counts_in(row_of(project))).to eq('new_tickets' => words('new_tickets', 1))
      expect(reader.reload.preference_store.overview_visit(organisation).keys).to eq(['last_view'])
    end

    it 'notes the visit also where the widget is not on the page' do
      Prosopite.pause do
        OverviewConfiguration.where(user: reader, organisation: organisation).delete_all
        reader.update_columns(preferences: reader.preferences.except('overview_visits'))
      end

      sign_in reader
      get organisation_root_path(organisation)

      expect(reader.reload.preference_store.overview_visit(organisation).keys).to eq(['last_view'])
    end
  end

  describe 'the queries' do
    def statements_of_the_counts
      sign_in reader
      capture_sql { get organisation_root_path(organisation) }.grep(/GROUP BY/)
    end

    # One grouped query per kind, whatever the number of projects and rows: the page of a person
    # with many projects must not cost more than the page of a person with one.
    it 'are as many for twenty projects with news as for one' do
      grant(reader, project, notes: 'read_only', documents: 'read_only', meetings: 'read_only')
      ticket('Neu')
      note
      few = statements_of_the_counts.size

      Prosopite.pause do
        20.times do |index|
          extra = new_project("Projekt Extra #{index}")
          make_token_owner_a_member(reader, organisation, projects: [extra])
          about = ticket("Neu #{index}", in_project: extra)
          comment(on: about)
        end
      end
      many = statements_of_the_counts.size

      expect(few).to eq(Overview::SinceLastVisit::KINDS.size - 1) # no project has a done value: that count asks nothing
      expect(many).to eq(few)
    end
  end
end
