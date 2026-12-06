# frozen_string_literal: true

require 'rails_helper'

# What: the rows of the sidebar inside an organisation, read from the rendered page in order.
#       On top the search field (one button that opens the search layer), then what comes to
#       the reader (overview, notifications, messages, the assistant), a hairline, then the
#       areas across the projects (times, meetings, people).
# Why:  the order and the hairline depend on rights and switches; each mix below is drawn and
#       read as a list. A pin of the search stored before pinning left stays in the
#       preferences and changes nothing.
RSpec.describe 'The rows of the sidebar inside an organisation', type: :request do
  let(:organisation) do
    create(:organisation, assistant_enabled: true, ai_enabled: true,
                          ai_provider: 'openai', ai_access_token: 'sk-org-own-1234567890abcdef')
  end
  let(:user) { create(:user) }
  let!(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  before { switch_conversations(on: true) }

  after { ActsAsTenant.current_tenant = nil }

  def role_with(*grants, admin: false)
    ActsAsTenant.with_tenant(organisation) do
      role = if admin
               create(:admin_role, organisation: organisation)
             else
               create(:role, organisation: organisation, title: "Role #{SecureRandom.hex(3)}")
             end
      grants.each { |category, action| create(:permission, role: role, category: category, action: action, allowed: true) }
      role
    end
  end

  def sign_in_member(role)
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
    sign_in user
  end

  def every_row_member
    sign_in_member(role_with(%w[assistant use_assistant], admin: true))
  end

  def sidebar(locale: 'de', headers: {})
    get organisation_notifications_path(organisation, state_filters: %w[read unread], locale: locale), headers: headers
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def notifications_href
    organisation_notifications_path(organisation_id: organisation.id)
  end

  # The block of the app rows: the parent of the list that holds the notifications row,
  # which every member who has the block sees.
  def rows_block(doc)
    link = doc.at_css(%(#sidebar a.sidebar-row[href="#{notifications_href}"]))
    expect(link).to be_present
    link.ancestors('ul').first.parent
  end

  # The rows of the block in order, a hairline as "|". A row's label is the text of its
  # link or button without what is hidden from a screen reader (icons, shortcut labels)
  # and without a trailing count.
  def rows(doc)
    rows_block(doc).element_children.flat_map do |child|
      case child.name
      when 'hr' then ['|']
      when 'ul' then child.css('> li').map { |li| row_label(li) }
      else []
      end
    end
  end

  def row_label(item)
    control = item.at_css('a, button').dup
    control.css('[aria-hidden="true"]').each(&:remove)
    control.text.squish.sub(/\s*\d+\z/, '')
  end

  def words(key, locale = :de)
    I18n.t(key, locale: locale)
  end

  def field
    words('navigation.search_placeholder')
  end

  def overview = words('navigation.org_dashboard')
  def notifications = I18n.t('navigation.notifications_label', count: 0, locale: :de)
  def messages = words('navigation.conversations')
  def assistant = words('navigation.assistant')
  def times = words('navigation.times')
  def meetings = words('navigation.all_meetings')
  def people = words('navigation.people')

  describe 'the search field' do
    %w[de en].each do |locale|
      it "is one button on top that opens the search layer, with the words and both shortcut labels (#{locale})" do
        every_row_member

        doc = sidebar(locale: locale)

        item = doc.at_css('#sidebar li#global-search-nav')
        expect(item).to be_present
        expect(rows_block(doc).at_css('li')).to eq(item)
        buttons = item.css('button')
        expect(buttons.size).to eq(1)
        button = buttons.first
        expect(button['type']).to eq('button')
        expect(button['data-action']).to eq('search-overlay#open')
        expect(button['aria-keyshortcuts']).to eq('Meta+K Control+K')
        expect(button['aria-haspopup']).to eq('dialog')
        expect(button['title']).to be_nil
        expect(button.at_css('.nav-search__label')&.text&.squish).to eq(I18n.t('navigation.search_placeholder', locale: locale))
        expect(button.css('kbd').map { |key| [key['data-keys-for'], key.text.squish, key['aria-hidden']] })
          .to contain_exactly(%w[apple ⌘K true], ['other', 'Ctrl K', 'true'])
        expect(item.css('form, input, select, textarea, a')).to be_empty
        expect(doc.at_css('#global-search-inline-bar')).to be_nil
      end
    end

    it 'has words of its own in English (a missing text falls back to German without a sound)' do
      expect(words('navigation.search_placeholder', :en)).not_to eq(words('navigation.search_placeholder', :de))
    end

    it 'is missing for a member who may not search, whose block still stands' do
      sign_in_member(role_with(%w[assistant use_assistant]))

      doc = sidebar

      expect(rows(doc)).to eq([notifications, messages, assistant])
      expect(doc.at_css('li#global-search-nav')).to be_nil
      expect(doc.at_css('[data-action="search-overlay#open"]')).to be_nil
    end
  end

  describe 'the order' do
    it 'reads field, overview, notifications, messages, assistant, hairline, times, meetings, people' do
      every_row_member

      doc = sidebar

      expect(rows(doc)).to eq([field, overview, notifications, messages, assistant, '|', times, meetings, people])
      hairlines = rows_block(doc).css('hr')
      expect(hairlines.size).to eq(1)
      expect(hairlines.first['class'].split).to contain_exactly('mx-3', 'my-2', 'border-cream-300')
    end

    it 'leaves the messages out while conversations are off, and nothing else moves' do
      switch_conversations(on: false)
      every_row_member

      expect(rows(sidebar)).to eq([field, overview, notifications, assistant, '|', times, meetings, people])
    end

    it 'puts the hairline right after the messages when there is no assistant' do
      organisation.update!(assistant_enabled: false)
      every_row_member

      expect(rows(sidebar)).to eq([field, overview, notifications, messages, '|', times, meetings, people])
    end

    it 'draws no hairline for a member with no row below it' do
      sign_in_member(role_with(%w[assistant use_assistant]))

      doc = sidebar

      expect(rows(doc)).to eq([notifications, messages, assistant])
      expect(rows_block(doc).css('hr')).to be_empty
    end

    it 'draws the hairline for a member with one row below it' do
      sign_in_member(role_with(%w[people view_people]))

      expect(rows(sidebar)).to eq([notifications, messages, '|', people])
    end

    # Each row below the hairline on its own: the second list stands only when one of them does,
    # so a condition left out of that test would take a member's only row away.
    it 'draws the hairline over the times when they are the only row below it' do
      sign_in_member(role_with)
      ActsAsTenant.with_tenant(organisation) do
        create(:project_permission, user: user, project: project, tickets_access: 'read_only')
        create(:time_session_permission, user: user, project: project, can_view_own: true)
      end

      expect(rows(sidebar)).to eq([field, overview, notifications, messages, '|', times])
    end

    it 'draws the hairline over the meetings when they are the only row below it' do
      sign_in_member(role_with)
      ActsAsTenant.with_tenant(organisation) do
        create(:project_permission, user: user, project: project, tickets_access: 'read_only', meetings_access: 'read_only')
      end

      expect(rows(sidebar)).to eq([field, notifications, messages, '|', meetings])
    end
  end

  describe 'the hooks and targets of the rows' do
    it 'keeps every target, icon and hook in the new order' do
      other = create(:organisation)
      ActsAsTenant.with_tenant(other) do
        create(:membership, user: user, organisation: other, role: create(:admin_role, organisation: other), active: true)
      end
      every_row_member

      block = rows_block(sidebar)

      targets = block.css('a.sidebar-row').to_h { |link| [link['href'], link.at_css('i')['class'][/bi-[\w-]+/]] }
      expect(targets).to eq(
        organisation_root_path(organisation_id: organisation.id) => 'bi-speedometer2',
        notifications_href => 'bi-bell',
        organisation_conversations_path(organisation_id: organisation.id) => 'bi-chat',
        organisation_time_sessions_path(organisation_id: organisation.id) => 'bi-clock-history',
        organisation_meetings_path(organisation_id: organisation.id) => 'bi-chat-quote',
        organisation_people_path(organisation_id: organisation.id) => 'bi-people'
      )
      trigger = block.at_css('li > button#assistant-panel-trigger')
      expect(trigger['data-controller']).to eq('assistant-trigger')
      expect(trigger['data-action']).to eq('click->assistant-trigger#toggle')
      expect(trigger['title']).to eq("#{assistant} (⌘J)")
      expect(trigger['aria-expanded']).to eq('false')
      expect(trigger['class'].split).not_to include('sidebar-row--active')
      expect(trigger.at_css('i.bi-stars')).to be_present
      expect(block.at_css(%(a.sidebar-row[href="#{notifications_href}"] turbo-frame#nav_notifications_count))).to be_present
      expect(block.css('a.sidebar-row__across').map { |link| link['href'] })
        .to contain_exactly(all_inboxes_path, all_conversations_path, all_people_path)
    end

    it 'draws the assistant row open while the panel is open' do
      every_row_member
      # A request header, as in assistant_panel_spec: the jar does not exist before the first request.
      open_panel = { 'Cookie' => "#{AssistantPanelState::COOKIE_NAME}=1:380" }

      trigger = rows_block(sidebar(headers: open_panel)).at_css('li > button#assistant-panel-trigger')

      expect(trigger['aria-expanded']).to eq('true')
      expect(trigger['class'].split).to include('sidebar-row--active')
      expect(trigger['title']).to eq("#{assistant} (⌘J)")
    end
  end

  describe 'a pin of the search stored before pinning left' do
    let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

    before do
      every_row_member
      stored = { 'sidebar_pins' => { organisation.id.to_s => { 'global' => ['search'] } } }
      user.update!(preferences: user.preferences.merge(stored))
    end

    it 'draws the field and no form among the rows' do
      doc = sidebar

      expect(doc.at_css('#sidebar li#global-search-nav button.nav-search')).to be_present
      expect(doc.at_css('#global-search-inline-bar')).to be_nil
      expect(rows_block(doc).css('form')).to be_empty
      expect(doc.css('#sidebar input[name="power_search_query"]')).to be_empty
      expect(rows(doc).first).to eq(field)
    end

    it 'lets a project be pinned and unpinned, and leaves the stored value where it was' do
      patch organisation_sidebar_pins_path(organisation_id: organisation.id), params: { project_id: project.id }, headers: turbo
      expect(response).to have_http_status(:ok)
      expect(user.reload.sidebar_pins.project_pinned?(organisation, project.id)).to be true

      patch organisation_sidebar_pins_path(organisation_id: organisation.id), params: { project_id: project.id }, headers: turbo
      expect(response).to have_http_status(:ok)
      expect(user.reload.sidebar_pins.project_pinned?(organisation, project.id)).to be false
      expect(user.preferences.dig('sidebar_pins', organisation.id.to_s, 'global')).to eq(['search'])
    end
  end

  it 'has no route at the old address of the pin' do
    expect(Rails.application.routes.recognize_path("/org/#{organisation.id}/sidebar_pins", method: :patch))
      .to include(controller: 'organisations/sidebar_pins', action: 'update')
    expect { Rails.application.routes.recognize_path("/org/#{organisation.id}/search_pin", method: :patch) }.to raise_error(ActionController::RoutingError)
  end
end
