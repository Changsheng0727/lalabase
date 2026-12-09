# frozen_string_literal: true

require 'rails_helper'

# What:  The settings of the notifications in the lane of an organisation's inbox
#        (?settings=1): drawn there and on the page of their own, one copy of sections
#        that each save a change at once (preferences-autosave, a JSON answer), the way
#        to them behind "···", and the answer of a form sent without JavaScript.
# Type:  Request spec.
# Why:   The lane and the page show the same sections, and the address decides which.
#        A save that failed must say so beside its section without the text of an
#        error, and a form without JavaScript must come back where it was sent from.
RSpec.describe 'The settings of the notifications in the lane of the inbox', type: :request do
  let(:organisation) { create(:organisation, name: 'Kanzlei Beispiel') }
  let(:user) { create(:user) }
  let(:scope) { 'views.organisations.notifications.preferences' }
  let(:all_view) { Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all') }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation))
    sign_in user
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def html = Nokogiri::HTML(response.body)

  def inbox(**query)
    get organisation_notifications_path(organisation, { state_filters: all_view }.merge(query))
  end

  def lane_params = JSON.parse(html.at_css('.inbox-page')['data-lane-params'])

  def json_patch(params)
    patch preferences_organisation_notifications_path(organisation), params: params,
                                                                     headers: { 'Accept' => 'application/json' }
  end

  describe 'the lane' do
    it 'opens with the settings on a full page' do
      inbox(settings: 1)

      expect(response).to have_http_status(:ok)
      expect(html.at_css('.inbox-page')['class']).to include('show-content')
      lane = html.at_css('turbo-frame#ticket_pane [data-inbox-settings-lane]')
      expect(lane).to be_present
      expect(lane.at_css('.inbox-lane-head').text).to include(I18n.t('views.organisations.notifications.index.settings'))
      expect(lane.at_css('[data-testid="notification-settings"]')).to be_present
    end

    it 'answers the frame of the lane with the settings alone' do
      get organisation_notifications_path(organisation, state_filters: all_view, settings: 1),
          headers: { 'Turbo-Frame' => 'ticket_pane' }

      expect(response).to have_http_status(:ok)
      expect(html.at_css('turbo-frame#ticket_pane [data-testid="notification-settings"]')).to be_present
      expect(html.at_css('#notifications_list_frame')).to be_nil
    end

    it 'shows a row named beside the settings: one thing stands in the lane' do
      notification = create(:notification, recipient: user, organisation: organisation)

      inbox(settings: 1, notification: notification.id)

      expect(response).to have_http_status(:ok)
      expect(html.at_css('.inbox-page')['class']).to include('show-content')
      expect(html.at_css('turbo-frame#ticket_pane').element_children).not_to be_empty
      expect(html.at_css('[data-inbox-settings-lane]')).to be_nil
    end

    it 'names the settings among the parameters of the lane, so the ✕ and Back take them out' do
      inbox

      expect(lane_params['selection']).to include(InboxHelper::INBOX_SETTINGS_PARAM)
      expect(lane_params['selection'].first).to eq('notification')
    end

    it 'leaves the lane shut without the parameter' do
      inbox

      expect(response).to have_http_status(:ok)
      expect(html.at_css('.inbox-page')['class']).not_to include('show-content')
      expect(html.at_css('[data-inbox-settings-lane]')).to be_nil
    end
  end

  describe 'the way to them' do
    # The address of the link is the page, which a browser without a script follows at
    # every width (below lg the lane is not drawn); the script opens the lane on a wide
    # screen from the lane's address beside it.
    it 'stands behind "···": the page without a script, the lane with the list state on a wide screen' do
      inbox(search: 'Angebot')

      link = html.at_css('#inbox_settings_link')
      expect(link['href']).to eq(preferences_organisation_notifications_path(organisation))
      lane = Rack::Utils.parse_nested_query(URI.parse(link['data-inbox-master-item-lane-url-value']).query)
      expect(lane).to include('settings' => '1', 'search' => 'Angebot', 'state_filters' => all_view)
      expect(link['data-turbo-frame']).to eq('ticket_pane')
      expect(link['data-controller']).to eq('inbox-master-item')
      expect(link['data-inbox-master-item-fullview-url-value'])
        .to eq(preferences_organisation_notifications_path(organisation))
    end

    it 'comes along with the answer of the search, and the search keeps the lane open' do
      inbox(settings: 1)
      expect(html.at_css('form.inbox-search input[type=hidden][name="settings"][value="1"]')).to be_present

      get organisation_notifications_path(organisation, state_filters: all_view, search: 'Angebot', settings: 1),
          headers: { 'Turbo-Frame' => 'notifications_list_frame' }

      stream = html.at_css('turbo-stream[action="replace"][target="inbox_settings_link"] template')
      expect(stream).to be_present
      lane = Nokogiri::HTML.fragment(stream.inner_html).at_css('a')['data-inbox-master-item-lane-url-value']
      expect(Rack::Utils.parse_nested_query(URI.parse(lane).query)).to include('search' => 'Angebot', 'settings' => '1')
    end
  end

  # The inbox above the organisations reads its list in a transaction of its own
  # (repeatable read), which the fixture transaction would nest.
  describe 'above the organisations', :real_transactions do
    it 'is not offered there' do
      other = create(:organisation)
      ActsAsTenant.with_tenant(other) do
        create(:membership, user: user, organisation: other, role: create(:admin_role, organisation: other))
      end

      get all_inboxes_path(state_filters: all_view)

      expect(response).to have_http_status(:ok)
      expect(html.at_css('#inbox_settings_link')).to be_nil
      expect(lane_params['selection']).not_to include(InboxHelper::INBOX_SETTINGS_PARAM)
    end
  end

  describe 'the sections' do
    it 'is one form per section, each saving itself and saying whom it applies to' do
      inbox(settings: 1)

      sections = html.css('[data-testid="notification-settings"] [data-settings-section]')
      expect(sections.map { |section| section['data-settings-section'] })
        .to eq(%w[tickets projects_documents system code_index])
      sections.each do |section|
        expect(section['data-controller']).to eq('preferences-autosave')
        expect(section.css('form').size).to eq(1)
        expect(section.at_css('[role="status"][data-preferences-autosave-target="status"]')).to be_present
      end
      expect(sections.first.text).to include(I18n.t("#{scope}.scope_all"))
      expect(sections.last.text).to include(I18n.t("#{scope}.scope_organisation", organisation: 'Kanzlei Beispiel'))
    end

    it 'draws every setting as a box with a tick named for a screen reader, without the old button at the end' do
      inbox(settings: 1)

      boxes = html.css('[data-testid="notification-settings"] input[type="checkbox"]')
      expect(boxes).not_to be_empty
      expect(html.css('[data-testid="notification-settings"] [role="switch"]')).to be_empty
      boxes.each { |box| expect(html.at_css("##{box['aria-labelledby']}").text).to be_present }
      email = I18n.t("#{scope}.event_channel_label", event: I18n.t('notifications.titles.index_failed'),
                                                     channel: I18n.t("#{scope}.th_email"))
      labelled = boxes.find { |box| box['name'] == 'preferences[index_failed][email][enabled]' }
      expect(html.at_css("##{labelled['aria-labelledby']}").text).to eq(email)
      expect(html.css('[data-testid="notification-settings"] noscript button[type=submit]').size).to eq(4)
    end

    it 'asks about the mail of messages only where conversations are on', :conversations_on do
      inbox(settings: 1)

      sections = html.css('[data-settings-section]').map { |section| section['data-settings-section'] }
      expect(sections).to eq(%w[tickets conversations projects_documents system code_index])
    end
  end

  # A box of the table of events shows the setting the delivery applies
  # (NotificationPreference.resolve_for): a channel without a row of its own is on. A
  # section sends every box it draws, so a box drawn empty where its channel is on
  # wrote "off" with one change for every channel of the section the person never touched.
  describe 'the boxes of the table of events' do
    def box(event_type, channel)
      html.at_css("input[type=checkbox][name='preferences[#{event_type}][#{channel}][enabled]']")
    end

    def delivered?(event_type, channel)
      NotificationPreference.resolve_for(user: user, event_type: event_type, channel: channel).should_deliver_now?
    end

    # What the form of a section sends after one box was clicked: every field as
    # drawn (the script sends FormData), that one checkbox the other way.
    def section_with_one_box_flipped(key, flipped)
      html.at_css("[data-settings-section='#{key}'] form").css('input[name]').filter_map do |input|
        next [input['name'], input['value']] unless input['type'] == 'checkbox'

        on = input['checked'].present?
        on = !on if input['name'] == flipped
        [input['name'], input['value']] if on
      end
    end

    def preference(organisation, event_type, enabled)
      NotificationPreference.create!(user: user, organisation: organisation, event_type: event_type, channel: 'email',
                                     enabled: enabled, frequency: enabled ? 'immediate' : 'never')
    end

    it 'shows what applies here: the row of this organisation, else the one for every organisation, else on' do
      preference(organisation, 'document_added', false)
      preference(nil, 'system_message', false)
      preference(nil, 'index_failed', false)
      preference(organisation, 'index_failed', true)

      inbox(settings: 1)

      expect(box('document_added', 'in_app')['checked']).to be_present
      expect(box('document_added', 'email')['checked']).to be_nil
      expect(box('system_message', 'email')['checked']).to be_nil
      expect(box('index_failed', 'email')['checked']).to be_present
    end

    # The suppressor holds back a row that is on but never delivered (frequency 'never', as
    # rows of older settings may be): drawn ticked, a change of another box of its section
    # wrote it on and immediate.
    it 'shows a channel held back by its frequency as off and keeps it held back' do
      NotificationPreference.create!(user: user, organisation: organisation, event_type: 'system_message',
                                     channel: 'email', enabled: true, frequency: 'never')
      NotificationPreference.create!(user: user, organisation: nil, event_type: 'system_message',
                                     channel: 'in_app', enabled: true, frequency: 'never')
      inbox(settings: 1)
      expect([box('system_message', 'email')['checked'], box('system_message', 'in_app')['checked']]).to all(be_nil)

      body = section_with_one_box_flipped('system', 'preferences[system_message][in_app][enabled]')
      patch preferences_organisation_notifications_path(organisation),
            params: Rack::Utils.parse_nested_query(URI.encode_www_form(body)),
            headers: { 'Accept' => 'application/json' }

      expect(response.parsed_body).to eq('success' => true, 'errors' => [])
      expect(delivered?('system_message', 'email')).to be(false)
      expect(delivered?('system_message', 'in_app')).to be(true)
    end

    it 'changes the one box clicked and leaves the channels nobody touched on' do
      inbox(settings: 1)
      body = section_with_one_box_flipped('projects_documents', 'preferences[document_added][email][enabled]')

      patch preferences_organisation_notifications_path(organisation),
            params: Rack::Utils.parse_nested_query(URI.encode_www_form(body)),
            headers: { 'Accept' => 'application/json' }

      expect(response.parsed_body).to eq('success' => true, 'errors' => [])
      expect([delivered?('document_added', 'in_app'), delivered?('project_announcement', 'in_app'),
              delivered?('project_announcement', 'email')]).to all(be(true))
      expect(delivered?('document_added', 'email')).to be(false)
    end
  end

  describe 'saving a section at once' do
    it 'stores the ticket settings and answers JSON' do
      json_patch(ticket_notifications: { on_status_change: '1', on_priority_change: '0',
                                         on_comment: '1', auto_follow_created: '1' })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq('success' => true, 'errors' => [])
      expect(user.reload.preferences.dig('ticket_notifications', 'on_priority_change')).to be(false)
    end

    it 'stores a section of the table of events and leaves the others alone' do
      NotificationPreference.create!(user: user, organisation: organisation, event_type: 'system_message',
                                     channel: 'email', enabled: true, frequency: 'immediate')

      json_patch(preferences: {
                   'document_added' => { 'in_app' => { 'enabled' => '1' }, 'email' => { 'enabled' => '0' } },
                   'project_announcement' => { 'in_app' => { 'enabled' => '0' }, 'email' => { 'enabled' => '1' } }
                 })

      expect(response.parsed_body).to eq('success' => true, 'errors' => [])
      rows = NotificationPreference.where(user: user, organisation: organisation)
      expect(rows.find_by(event_type: 'document_added', channel: 'email').enabled).to be(false)
      expect(rows.find_by(event_type: 'project_announcement', channel: 'email').enabled).to be(true)
      expect(rows.find_by(event_type: 'system_message', channel: 'email').enabled).to be(true)
    end

    it 'says that it failed without the text of the error' do
      allow(Notifications::UpdatePreferencesService).to receive(:call)
        .and_return(success: false, error: 'Failed to update preferences: PG::Error at notification_preferences')

      json_patch(preferences: { 'system_message' => { 'in_app' => { 'enabled' => '1' } } })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq('success' => false,
                                         'errors' => [I18n.t('flash.notifications.event_settings_failed')])
    end

    # In production an unexpected error of the actor is a failure carrying the exception's
    # own text (BaseActor#handle_unexpected_error, code :internal_error).
    it 'says that the mail question failed without the text of an unexpected error' do
      failure = Actors::BaseActor::Result.new(success: false, code: :internal_error,
                                              errors: ['PG::ConnectionBad: connection to server failed'])
      allow(Actors::SetConversationMail).to receive(:call).and_return(failure)
      choice = (User::NotificationSettings::CONVERSATION_MAIL_CHOICES - [user.notification_settings.conversation_mail]).first

      json_patch(conversation_notifications: { mail: choice })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq('success' => false,
                                         'errors' => [I18n.t('flash.notifications.conversation_settings_failed')])
    end
  end

  describe 'a form sent without JavaScript' do
    it 'comes back into the lane it was sent from' do
      patch preferences_organisation_notifications_path(organisation),
            params: { return_to: 'lane', ticket_notifications: { on_comment: '0' } }

      expect(response).to redirect_to(organisation_notifications_path(organisation, state_filters: all_view, settings: 1))
      expect(flash[:notice]).to eq(I18n.t('flash.notifications.ticket_settings_saved'))
    end

    # A form of the lane carries the list beside it, so the answer leads back to that
    # list with the settings open, not to a bare inbox.
    it 'comes back into the lane beside the list it was sent from, with its search and view' do
      unread = Inbox::MasterListPresenter::STATUS_VIEWS.fetch('unread')
      inbox(settings: 1, search: 'Angebot', state_filters: unread)
      form = html.at_css("[data-settings-section='tickets'] form")
      fields = form.css('input[name]').filter_map do |input|
        [input['name'], input['value']] unless input['type'] == 'checkbox' && input['checked'].blank?
      end

      patch form['action'], params: Rack::Utils.parse_nested_query(URI.encode_www_form(fields))

      back = URI.parse(response.location)
      expect(back.path).to eq(organisation_notifications_path(organisation))
      expect(Rack::Utils.parse_nested_query(back.query))
        .to eq('settings' => '1', 'search' => 'Angebot', 'state_filters' => unread)
    end

    it 'comes back to the page otherwise, the answer in the reader\'s language' do
      patch preferences_organisation_notifications_path(organisation),
            params: { return_to: 'page', preferences: { 'system_message' => { 'in_app' => { 'enabled' => '1' } } } }

      expect(response).to redirect_to(preferences_organisation_notifications_path(organisation))
      expect(flash[:notice]).to eq(I18n.t('flash.notifications.event_settings_saved'))
    end

    it 'takes no other place to return to' do
      patch preferences_organisation_notifications_path(organisation),
            params: { return_to: 'https://example.com/elsewhere', ticket_notifications: { on_comment: '1' } }

      expect(response).to redirect_to(preferences_organisation_notifications_path(organisation))
    end
  end

  describe 'the page of the settings' do
    it 'shows the same sections and leads a wide screen into the lane' do
      get preferences_organisation_notifications_path(organisation)

      expect(response).to have_http_status(:ok)
      hop = html.at_css('[data-controller="inbox-settings-page"]')
      lane = Rack::Utils.parse_nested_query(URI.parse(hop['data-inbox-settings-page-lane-url-value']).query)
      expect(lane).to eq('settings' => '1', 'state_filters' => all_view)
      expect(hop.at_css('.width-capped [data-testid="notification-settings"]')).to be_present
      expect(hop.css('form input[name="return_to"]').map { |field| field['value'] }.uniq).to eq(['page'])
    end

    # The link behind "···" names the lane as its frame (_settings_link). Clicked before its
    # script listens, Turbo asks this page into the lane, where it has no frame of its own.
    it 'answers a request for the frame of the lane with a full visit of the page' do
      get preferences_organisation_notifications_path(organisation), headers: { 'Turbo-Frame' => 'ticket_pane' }

      expect(response).to have_http_status(:ok)
      expect(html.at_css('meta[name="turbo-visit-control"][content="reload"]')).to be_present
      expect(html.at_css('[data-testid="notification-settings"]')).to be_nil
    end
  end
end
