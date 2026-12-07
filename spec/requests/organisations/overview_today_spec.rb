# frozen_string_literal: true

require 'rails_helper'

# The overview widget "Heute" (Overview::Today, Overview::TodayComponent), on the page: which
# groups it draws and in which order, and what it never shows. A ticket of a project the reader may
# not open, another person's notification, and the title of a conversation never reach it.
RSpec.describe 'Overview widget "Heute"', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:colleague) { create(:user) }
  let(:project) { new_project('Projekt Alpha') }
  let(:closed_project) { new_project('Projekt Geschlossen') }

  before do
    switch_conversations(on: false)
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause do
      make_token_owner_a_member(reader, organisation, projects: [project])
      make_token_owner_a_member(colleague, organisation, projects: [project, closed_project])
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def new_project(name)
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: name) }
  end

  def ticket(title, assignee: reader, due_date: nil, priority: nil, status: nil, in_project: project)
    Prosopite.pause do
      created = create(:ticket, project: in_project, organisation: organisation, creator: colleague, title: title)
      created.assignees << assignee if assignee
      attributes = created.custom_attributes.merge('due_date' => due_date&.iso8601, 'priority' => priority).compact
      attributes['status'] = status if status
      created.update_columns(custom_attributes: attributes)
      created
    end
  end

  def mention(recipient: reader, read: false)
    Prosopite.pause do
      about = ticket('Erwaehnt in', assignee: nil)
      create(:notification, recipient: recipient, actor: colleague, organisation: organisation, project: project,
                            notifiable: about, channel: 'in_app', event_type: 'mention',
                            state: read ? 'read' : 'queued')
    end
  end

  def today_widget
    sign_in reader
    get organisation_root_path(organisation)
    expect(response).to have_http_status(:ok)

    heading = Nokogiri::HTML(response.body).css('h2').find { |node| node.text.strip == I18n.t('overview.widgets.today') }
    raise 'no widget "Heute" on the page' unless heading

    heading.parent.parent
  end

  def group_names(widget)
    widget.css('section').map { |section| section['aria-label'] }
  end

  def label(key)
    I18n.t("overview.today.group_#{key}")
  end

  it 'draws only the groups that hold a row, from the most urgent on, each ticket once' do
    ticket('Gestern faellig', due_date: Date.current - 1, priority: 'Hoch')
    ticket('Heute faellig', due_date: Date.current)
    ticket('Wichtig ohne Termin', priority: 'Hoch')
    ticket('Irgendwann')

    widget = today_widget

    expect(group_names(widget)).to eq([label('overdue'), label('due_today'), label('high_priority')])
    text = widget.text.squish
    # High priority AND overdue: only under "overdue".
    expect(text.scan('Gestern faellig').size).to eq(1)
    expect(text).to include("#{label('overdue')} (1)", "#{label('high_priority')} (1)")
    # Not due, not urgent: it waits for the other tickets of the organisation, not here.
    expect(text).not_to include('Irgendwann')
  end

  it 'puts a ticket that waits at the end of its group, with the hourglass of the ticket list' do
    waiting = ticket('Wartet auf Zulieferung', due_date: Date.current - 3)
    ticket('Kann sofort los', due_date: Date.current - 1)
    Prosopite.pause do
      blocker = ticket('Zulieferung', assignee: colleague)
      TicketRelation.create!(source_ticket: blocker, target_ticket: waiting, relation_type: :blocks)
    end

    rows = today_widget.css('section').first.css('li')

    expect(rows.map { |row| row.text.squish }).to match([a_string_including('Kann sofort los'),
                                                         a_string_including('Wartet auf Zulieferung')])
    expect(rows.last.css('.ticket-waiting-mark')).to be_present
    expect(rows.first.css('.ticket-waiting-mark')).to be_empty
  end

  it 'shows a past-due ticket even when its status closes tickets in another project' do
    other = new_project('Projekt Beta')
    make_token_owner_a_member(reader, organisation, projects: [other])
    option = { 'value' => 'review', 'system_functions' => ['is_closed'] }
    create(:ticket_attribute_definition, :select, project: other, name: 'status', options: { 'allowed_values' => [option] })
    ticket('Ohne Termin', in_project: other)
    ticket('Abgeschlossen', due_date: Date.yesterday, status: 'review', in_project: other)
    ticket('Zur Prüfung', due_date: Date.yesterday, status: 'review')

    widget = today_widget
    expect(group_names(widget)).to eq([label('overdue')])
    expect(widget.css('section li').map { |row| row.text.squish }).to match([a_string_including('Zur Prüfung')])
  end

  it 'reads no ticket of a project the reader may not open, even one assigned to them' do
    ticket('Im geschlossenen Projekt', due_date: Date.current - 1, in_project: closed_project)
    ticket('Im offenen Projekt', due_date: Date.current - 1)

    text = today_widget.text

    expect(text).to include('Im offenen Projekt')
    expect(text).not_to include('Im geschlossenen Projekt', 'Projekt Geschlossen')
  end

  it 'lists my unread mentions by event and who, each leading to its own address' do
    unread = mention
    mention(read: true)
    mention(recipient: colleague)

    widget = today_widget
    section = widget.css('section').find { |node| node['aria-label'] == label('unread') }

    expect(section.css('li').size).to eq(1)
    expect(section.text).to include(I18n.t('notifications.titles.mention'))
    expect(section.css('a').first['href']).to eq(open_organisation_notification_path(organisation, unread))
  end

  describe 'a row about a conversation' do
    def conversation_row
      Prosopite.pause do
        unread_conversation_rows(organisation: organisation, recipient: reader, author: colleague).first
      end
    end

    it 'is named by its event, never by the conversation, where conversations are off' do
      row, conversation = conversation_row

      section = today_widget.css('section').find { |node| node['aria-label'] == label('unread') }

      expect(section.text).to include(I18n.t('notifications.titles.conversation_posted'))
      expect(section.text).not_to include(conversation.title)
      expect(section.css('a').first['href']).to eq(open_organisation_notification_path(organisation, row))
    end

    it 'is left to "Nachrichten" where conversations are on' do
      organisation.update!(conversations_enabled: true)
      _row, conversation = conversation_row

      widget = today_widget

      expect(group_names(widget)).not_to include(label('unread'))
      expect(widget.text).not_to include(conversation.title, I18n.t('notifications.titles.conversation_posted'))
    end
  end

  it 'fills a quiet list with the other open tickets of the organisation, not a busy one' do
    ticket('Von jemand anderem', assignee: colleague)
    ticket('Im geschlossenen Projekt', assignee: colleague, in_project: closed_project)

    expect(group_names(today_widget)).to eq([label('other_open')])
    expect(today_widget.text).to include('Von jemand anderem')
    expect(today_widget.text).not_to include('Im geschlossenen Projekt')

    5.times { |i| ticket("Mein Termin #{i}", due_date: Date.current - 1) }

    expect(group_names(today_widget)).to eq([label('overdue')])
  end

  it 'says once that nothing is waiting' do
    expect(today_widget.text.squish).to eq("#{I18n.t('overview.widgets.today')} #{I18n.t('overview.today.empty')}")
  end
end
