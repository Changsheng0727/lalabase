# frozen_string_literal: true

require 'rails_helper'

# With real clicks: the settings of the notifications open in the lane of the inbox
# ("···" › Einstellungen), a tick saves at once and says so beside its section, the ✕
# shuts the lane and Back brings it again. A link that leads to the page of the settings
# lands in the lane on a wide screen; below lg the page is where they are. What the
# request spec cannot see: the frame load, the address, the box as a click target, the
# save without a button (inbox_master_item_controller, preferences_autosave_controller,
# inbox_settings_page_controller) and the ground the lane stands on while it shows them.
RSpec.describe 'The settings of the notifications in the lane of the inbox', type: :system do
  before { Prosopite.pause }
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user, language_preference: 'de') }
  let(:scope) { 'views.organisations.notifications.preferences' }
  let(:all_view) { Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all') }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation,
                          role: create(:admin_role, organisation: organisation), active: true)
    end
    login_as(user, scope: :user)
  end

  def saved_text = I18n.t("#{scope}.autosave.saved")

  def open_settings_from_the_menu
    visit organisation_notifications_path(organisation, state_filters: all_view)
    wait_for_stimulus('#inbox_settings_link', 'inbox-master-item')
    find('summary.more-menu__trigger').click
    click_link I18n.t('views.organisations.notifications.index.settings')
  end

  def section(key) = find("[data-settings-section='#{key}']")

  def query = Rack::Utils.parse_nested_query(URI.parse(page.current_url).query)

  # The ground of the lane as the browser draws it, and a colour token in the same form.
  def lane_ground
    page.evaluate_script("getComputedStyle(document.querySelector('.inbox-page .column.content')).backgroundColor")
  end

  def token(name)
    channels = page.evaluate_script("getComputedStyle(document.documentElement).getPropertyValue('--#{name}')")
    "rgb(#{channels.split.join(', ')})"
  end

  # "Gespeichert" says that a save of the section went through; the row is read until it
  # holds what was chosen.
  def eventually(&)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + Capybara.default_max_wait_time
    sleep 0.05 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    yield
  end

  context 'on a wide screen' do
    before { page.current_window.resize_to(1440, 1000) }

    it 'opens in the lane, saves a tick at once, shuts with the ✕ and comes back with Back' do
      open_settings_from_the_menu

      expect(page).to have_css('.layout.show-content [data-inbox-settings-lane]')
      expect(page).to have_css('details.more-menu:not([open])')
      expect(query).to include('settings' => '1')

      within(section('tickets')) do
        expect(page).to have_no_button(I18n.t("#{scope}.save"))
        expect(page).to have_checked_field(I18n.t("#{scope}.on_comment"))
        find('label.neo-checkbox', text: I18n.t("#{scope}.on_comment")).click
        expect(page).to have_unchecked_field(I18n.t("#{scope}.on_comment"))
        expect(page).to have_css('[role="status"][data-state="saved"]', text: saved_text)
      end
      expect(eventually { user.reload.preferences.dig('ticket_notifications', 'on_comment') == false }).to be(true)
      expect(section('system')).to have_no_css('[role="status"]', text: saved_text)

      find('[data-inbox-settings-lane] [data-lane-close]').click
      expect(page).to have_css('.layout.hide-content')
      expect(page).to have_no_css('[data-inbox-settings-lane]', visible: :visible)
      expect(query).not_to have_key('settings')

      page.go_back
      expect(page).to have_css('.layout.show-content [data-inbox-settings-lane]')
      expect(query).to include('settings' => '1')
    end

    # Without a row of its own a channel is on (NotificationPreference.resolve_for), and its
    # box says so; a click takes the tick away in this organisation.
    it 'saves a tick of the table of events in this organisation' do
      open_settings_from_the_menu

      within(section('code_index')) do
        expect(page).to have_checked_field('checkbox_preferences_index_failed__email__enabled_')
        find("label[for='checkbox_preferences_index_failed__email__enabled_']").click
        expect(page).to have_unchecked_field('checkbox_preferences_index_failed__email__enabled_')
        expect(page).to have_css('[role="status"][data-state="saved"]', text: saved_text)
      end

      email = -> { NotificationPreference.find_by(user: user, organisation: organisation, event_type: 'index_failed', channel: 'email') }
      expect(eventually { email.call&.enabled? == false }).to be(true)
    end

    # The menu that holds the link shuts with the click, and the focus would fall to the top of
    # the document, the list between it and the lane.
    it 'takes the keyboard into the lane it opens' do
      visit organisation_notifications_path(organisation, state_filters: all_view)
      wait_for_stimulus('#inbox_settings_link', 'inbox-master-item')
      find('summary.more-menu__trigger').send_keys(:enter)
      find('#inbox_settings_link').send_keys(:enter)

      expect(page).to have_css('.layout.show-content [data-inbox-settings-lane] :focus')
      page.send_keys(:tab)
      expect(page).to have_css('[data-inbox-settings-lane] :focus')
    end

    # A cold cache loads every controller after the page shows; until then Turbo takes the
    # link into the lane's frame, the page answers with a full visit of itself, and the page
    # leads into the lane.
    it 'reaches the lane from the link before its script listens' do
      visit organisation_notifications_path(organisation, state_filters: all_view)
      wait_for_stimulus('#inbox_settings_link', 'inbox-master-item')
      page.execute_script("document.getElementById('inbox_settings_link').removeAttribute('data-controller')")
      find('summary.more-menu__trigger').click
      click_link I18n.t('views.organisations.notifications.index.settings')

      expect(page).to have_css('.layout.show-content [data-inbox-settings-lane]')
      expect(query).to include('settings' => '1')
    end

    # The settings say how the list behaves; they are no row opened from it. So the lane
    # stands on the tinted ground of the column picker while it shows them, and on the
    # white of an opened row otherwise.
    it 'stands on the tinted ground of the column picker while it shows the settings' do
      visit organisation_notifications_path(organisation, state_filters: all_view)
      expect(page).to have_css('.layout.hide-content')
      expect(lane_ground).to eq(token('white'))

      visit organisation_notifications_path(organisation, state_filters: all_view, settings: 1)
      expect(page).to have_css('.layout.show-content [data-inbox-settings-lane]')
      expect(token('cream-100')).not_to eq(token('white'))
      expect(lane_ground).to eq(token('cream-100'))
    end

    it 'leads a link to the page of the settings into the lane' do
      visit preferences_organisation_notifications_path(organisation)

      expect(page).to have_css('.layout.show-content [data-inbox-settings-lane]')
      expect(page).to have_current_path(organisation_notifications_path(organisation, state_filters: all_view, settings: 1))
    end
  end

  context 'below lg, where the inbox has no lane' do
    before { page.current_window.resize_to(800, 1000) }

    it 'leads to the page of the settings, which stays' do
      open_settings_from_the_menu

      expect(page).to have_current_path(preferences_organisation_notifications_path(organisation))
      expect(page).to have_css('.width-capped [data-testid="notification-settings"]')

      within(section('tickets')) do
        find('label.neo-checkbox', text: I18n.t("#{scope}.on_status_change")).click
        expect(page).to have_css('[role="status"][data-state="saved"]', text: saved_text)
      end
      expect(page).to have_current_path(preferences_organisation_notifications_path(organisation))
    end

    # A save that gets no answer (the network) fails inside the browser, whose message is
    # its own and English ("Failed to fetch"); only the server's reasons are the reader's.
    it 'says that a save that reached nobody failed, in the reader\'s language alone' do
      visit preferences_organisation_notifications_path(organisation)
      wait_for_stimulus("[data-settings-section='tickets']", 'preferences-autosave')
      page.execute_script(<<~JS)
        const send = window.fetch
        window.fetch = (address, options) => String(address).endsWith("/inbox/preferences")
          ? Promise.reject(new TypeError("Failed to fetch")) : send(address, options)
      JS

      within(section('tickets')) do
        find('label.neo-checkbox', text: I18n.t("#{scope}.on_comment")).click
        expect(page).to have_css('[role="status"][data-state="failed"]')
        expect(find('[role="status"]').text).to eq(I18n.t("#{scope}.autosave.failed"))
      end
    end
  end
end
