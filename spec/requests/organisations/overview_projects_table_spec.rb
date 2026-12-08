# frozen_string_literal: true

require 'rails_helper'

# The project table of the overview (plan of the overview 5.4): every count is the length of the
# list its link opens. The status names are chosen so that a pooled list of done values gives the
# wrong answer: "Closed" is done in project X and still in progress in project Y, and "Later" is
# the backlog of X. Each ticket is judged by its own project, in the count and in the list.
RSpec.describe 'Overview widget "Projekte"', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:project_x) { new_project('Projekt X') }
  let(:project_y) { new_project('Projekt Y') }
  let(:hidden_project) { new_project('Projekt Geheim') }

  before do
    switch_conversations(on: false)
    ActsAsTenant.current_tenant = organisation
    status_field(project_x, [['Open', ['is_new']], ['Closed', ['is_closed']], ['Later', ['is_backlog']]])
    status_field(project_y, [['Open', ['is_new']], ['Closed', ['is_in_progress']], ['Done', ['is_completed']]])
    status_field(hidden_project, [['Open', ['is_new']]])
    Prosopite.pause do
      make_token_owner_a_member(reader, organisation, projects: [project_x, project_y])
      create(:overview_configuration, user: reader, organisation: organisation,
                                      layout: [{ 'widgets' => %w[projects_table] }])
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def new_project(name)
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: name) }
  end

  def status_field(project, options_list)
    allowed_values = options_list.map do |value, functions|
      { 'value' => value, 'labels' => { 'de' => value }, 'system_functions' => functions }
    end
    create(:ticket_attribute_definition, project: project, name: 'status', field_type: 'select', system: true,
                                         options: { 'allowed_values' => allowed_values })
  end

  def ticket(project, status, due_date: nil, updated_at: nil)
    Prosopite.pause do
      attributes = { 'status' => status, 'due_date' => due_date&.iso8601 }.compact
      create(:ticket, project: project, organisation: organisation, custom_attributes: attributes).tap do |created|
        created.update_columns(updated_at: updated_at) if updated_at
      end
    end
  end

  def overview
    sign_in reader
    get organisation_root_path(organisation)
    expect(response).to have_http_status(:ok)
    table = Nokogiri::HTML(response.body).at_css('[data-overview-projects-table]')
    raise 'no project table on the page' unless table

    table
  end

  def cell(table, project, column)
    row = table.at_css("tr[data-project-row='#{project.id}']")
    raise "no row for #{project.name}" unless row

    row.at_css("td[data-column='#{column}']")
  end

  # The ticket ids the linked list shows.
  def listed_ids(href)
    get href
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css('tr[data-ticket-id]').map { |row| row['data-ticket-id'] }
  end

  def link_of(table, project, column)
    link = cell(table, project, column).at_css('a')
    raise "no link in #{column} of #{project.name}" unless link

    link
  end

  it 'counts the open and overdue tickets of each project by its own statuses, as the linked lists show them' do
    open_x = ticket(project_x, 'Open', due_date: Date.current - 2)
    ticket(project_x, 'Closed', due_date: Date.current - 2)
    ticket(project_x, 'Later', due_date: Date.current - 2)
    no_status_x = ticket(project_x, nil)
    closed_y = ticket(project_y, 'Closed', due_date: Date.current - 1)
    open_y = ticket(project_y, 'Open', due_date: Date.current)
    ticket(project_y, 'Done', due_date: Date.current - 3)
    ticket(hidden_project, 'Open', due_date: Date.current - 1)

    table = overview

    expect(link_of(table, project_x, 'open').text.strip).to eq('2')
    expect(link_of(table, project_x, 'overdue').text.strip).to eq('1')
    expect(link_of(table, project_y, 'open').text.strip).to eq('2')
    # Due today is not overdue.
    expect(link_of(table, project_y, 'overdue').text.strip).to eq('1')
    expect(table.text).not_to include('Projekt Geheim')

    expect(listed_ids(link_of(table, project_x, 'open')['href'])).to contain_exactly(open_x.id, no_status_x.id)
    expect(listed_ids(link_of(table, project_x, 'overdue')['href'])).to contain_exactly(open_x.id)
    expect(listed_ids(link_of(table, project_y, 'open')['href'])).to contain_exactly(closed_y.id, open_y.id)
    expect(listed_ids(link_of(table, project_y, 'overdue')['href'])).to contain_exactly(closed_y.id)
  end

  it 'puts the project with the most overdue tickets first' do
    ticket(project_y, 'Open', due_date: Date.current - 1)

    rows = overview.css('tr[data-project-row]').map { |row| row['data-project-row'] }

    expect(rows).to eq([project_y.id, project_x.id])
  end

  it 'marks the last activity of a project whose open tickets did not move for STALE_DAYS days' do
    stale_days = Overview::ProjectsTableComponent::STALE_DAYS
    ticket(project_x, 'Open', updated_at: (stale_days + 1).days.ago)
    ticket(project_y, 'Open', updated_at: 1.day.ago)

    table = overview

    stale = cell(table, project_x, 'last_activity')
    expect(stale['data-stale']).not_to be_nil
    expect(stale.text).to include(I18n.t('dashboard.briefing.sections.projects.table.stale', count: stale_days))
    expect(cell(table, project_y, 'last_activity')['data-stale']).to be_nil
  end

  # The rule is the open tickets': a done ticket edited yesterday does not make the open ones move.
  it 'marks a project whose open tickets did not move, whatever its closed tickets did' do
    stale_days = Overview::ProjectsTableComponent::STALE_DAYS
    ticket(project_x, 'Open', updated_at: (stale_days + 20).days.ago)
    ticket(project_x, 'Closed', updated_at: 1.day.ago)

    stale = cell(overview, project_x, 'last_activity')

    expect(stale['data-stale']).not_to be_nil
  end

  it 'takes the open count and its latest activity from the same snapshot when the last ticket closes' do
    recent = ticket(project_x, 'Open', updated_at: 1.day.ago)
    closed = false
    after_count = lambda do |*, payload|
      next if closed || !payload[:sql].match?(/COUNT\(\*\).*FROM "tickets".*GROUP BY "tickets"."project_id"/m)

      closed = true
      recent.update_column(:custom_attributes, recent.custom_attributes.merge('status' => 'Closed'))
    end

    table = ActiveSupport::Notifications.subscribed(after_count, 'sql.active_record') { overview }

    expect(closed).to be(true)
    expect(cell(table, project_x, 'open').text.strip).to eq('1')
    expect(cell(table, project_x, 'last_activity')['data-stale']).to be_nil
  end

  # Two options whose values differ only in case are one value (the reader of the options), and
  # the function of one is the function of both: the count leaves out tickets of either spelling,
  # and so must the list its link opens.
  it 'leaves out every spelling of a done value, in the count and in the list' do
    definition = TicketAttributeDefinition.find_by!(project: project_y, name: 'status')
    options = definition.options.deep_dup
    options['allowed_values'] << { 'value' => 'done', 'labels' => { 'de' => 'done' }, 'system_functions' => [] }
    definition.update_columns(options: options)
    open_y = ticket(project_y, 'Open')
    ticket(project_y, 'Done')
    ticket(project_y, 'done')

    link = link_of(overview, project_y, 'open')

    expect(link.text.strip).to eq('1')
    expect(listed_ids(link['href'])).to contain_exactly(open_y.id)
  end

  it 'keeps tickets with an older status spelling out of both links after a case-only rename' do
    open_ticket = ticket(project_y, 'Open', due_date: Date.yesterday)
    ticket(project_y, 'Done', due_date: Date.yesterday)
    definition = TicketAttributeDefinition.find_by!(project: project_y, name: 'status')
    options = definition.options.deep_dup
    options['allowed_values'].find { |option| option['value'] == 'Done' }['value'] = 'DONE'
    definition.update!(options: options)

    table = overview

    open_link = link_of(table, project_y, 'open')
    overdue_link = link_of(table, project_y, 'overdue')
    expect(open_link.text.strip).to eq('1')
    expect(overdue_link.text.strip).to eq('1')
    expect(listed_ids(open_link['href'])).to contain_exactly(open_ticket.id)
    expect(listed_ids(overdue_link['href'])).to contain_exactly(open_ticket.id)
  end

  describe 'the hours not billed yet' do
    def book(minutes, group: nil)
      Prosopite.pause do
        create(:time_session, project: project_x, organisation: organisation, creator: reader,
                              time_session_group: group, billed: false, duration: minutes, occurred_on: 2.months.ago)
      end
    end

    it 'sums both buckets not billed yet and links to exactly those hours of the project, over all time' do
      # Time access through the role: an account admin reads every project's hours.
      Membership.find_by!(user: reader, organisation: organisation)
                .update!(role: create(:role, organisation: organisation, title: 'account_admin'))
      book(90)
      book(30, group: create(:time_session_group, organisation: organisation, creator: reader))
      Prosopite.pause do
        create(:time_session, project: project_x, organisation: organisation, creator: reader,
                              billed: true, duration: 600, occurred_on: 2.months.ago)
      end

      link = link_of(overview, project_x, 'unbilled')

      # In the reader's language, as the sentence above the widgets writes hours.
      expect(link.text.strip).to eq('2,0 h')
      query = Rack::Utils.parse_nested_query(URI.parse(link['href']).query)
      expect(query).to include('project_id_filter' => project_x.id, 'date_range' => 'all',
                               'status_filters' => %w[in_billing without_billing])
    end

    # The total sums the rows the table shows, and no list shows exactly those: the time list
    # filters one project, or none and then shows the archived and the left-out projects too.
    # The widget "Zeit und Abrechnung" links every hour not billed yet.
    it 'writes the total in the reader\'s language and links it nowhere' do
      Membership.find_by!(user: reader, organisation: organisation)
                .update!(role: create(:role, organisation: organisation, title: 'account_admin'))
      book(90)

      total = overview.at_css('tfoot').css('td')[3]

      expect(total.text.squish).to eq('1,5 h')
      expect(total.at_css('a')).to be_nil
    end

    it 'has no column for a reader without time access' do
      book(90)

      table = overview

      expect(table.css('tr[data-project-row]')).not_to be_empty
      expect(table.css("td[data-column='unbilled']")).to be_empty
      expect(table.text).not_to include(I18n.t('dashboard.briefing.sections.projects.table.unbilled'))
    end
  end
end
