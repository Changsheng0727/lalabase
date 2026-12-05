# frozen_string_literal: true

require 'rails_helper'

# One message from the first word to the read, with two browsers and real clicks, in an
# organisation whose own switch is on: Ben writes to Ada.
#
# A message has a place of its own. This example walks the whole way once and says at
# every step where it shows and where it does not:
# * it is counted at "Nachrichten" in the sidebar, and "Mitteilungen" keeps its number;
# * the inbox of the organisation lists Ada's ticket notification and no row of it;
# * in "Nachrichten" the conversation opens beside the list, the page books the read of
#   what it showed, and the count at "Nachrichten" goes;
# * the address of the notification row, as a mail carries it, leads into "Nachrichten"
#   with the conversation open;
# * on a phone the dot at "Mehr" stands while the message is unread and goes with the read.
# The parts are pinned one by one elsewhere (the lists and counts, the doors, the list
# with its lane, the dot); here they are held together.
#
# The broadcast of the two numbers is a job (Notifications::BroadcastService). The
# examples hold the jobs on the test adapter and run the broadcasts once the write is
# done, as the worker would.
RSpec.describe 'A message reaches its reader in the place of the messages', :ci_guard, type: :system do
  let(:organisation) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Leserin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Schreiber') }
  let(:project) { create(:project, organisation: organisation) }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    Prosopite.pause
    # The switch of the instance is off: the organisation's own switch is the one that is on.
    switch_conversations(on: false)
    ActsAsTenant.current_tenant = organisation
    [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
    # The newest message counts as shown after a moment on screen; a short one here.
    stub_const('ConversationsHelper::READ_AFTER_MS', 400)
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def inbox_path = organisation_notifications_path(organisation, state_filters: %w[read unread])
  def list_path(**lane) = organisation_conversations_path(organisation, **lane)
  def row(conversation) = "#conversation_row_#{conversation.id}"
  def lane_title = '#ticket_pane #ticket_display_frame [data-lane-title]'
  def inbox_row(notification) = "#inbox_master_list [data-notification-id='#{notification.id}']"

  def notification_about(conversation)
    Notification.find_by!(recipient_id: ada.id, notifiable_type: 'Conversation', notifiable_id: conversation.id)
  end

  # The broadcasts a write enqueued (the two numbers of the navigation among them),
  # sent now, as the worker would send them.
  def send_broadcasts
    perform_enqueued_jobs(only: [Turbo::Streams::BroadcastJob, Turbo::Streams::ActionBroadcastJob])
  end

  # Every stream of the page is connected: a broadcast sent from here on reaches it.
  def wait_for_streams
    page.document.synchronize do
      pending = page.evaluate_script("document.querySelectorAll('turbo-cable-stream-source:not([connected])').length")
      raise Capybara::ExpectationNotMet, "#{pending} streams are not connected yet" unless pending.zero?
    end
  end

  # The number a row of the sidebar shows, as text: "" while it shows none.
  def sidebar_count(frame)
    page.evaluate_script(<<~JS)
      (() => {
        const pill = document.querySelector('#sidebar turbo-frame##{frame} [data-unread-marker="count"]')
        return pill && !pill.classList.contains('hidden') ? pill.textContent.trim() : ''
      })()
    JS
  end

  def expect_sidebar_counts(notifications:, messages:)
    page.document.synchronize(10) do
      shown = [sidebar_count('nav_notifications_count'), sidebar_count('nav_messages_count')]
      shown == [notifications, messages] or raise Capybara::ExpectationNotMet, "the sidebar shows #{shown.inspect}"
    end
  end

  # The page has told the server that it showed this post.
  def expect_said_shown(post)
    expect(page).to have_css("[data-controller~='conversation-read'][data-conversation-read-read-value='#{post.id}']", wait: 10)
  end

  # A reload, a Turbo visit included, takes both marks away.
  def mark_page
    page.execute_script("window.messageSpecMark = 'kept'; document.body.dataset.messageSpecMark = 'kept'")
  end

  def page_marks = page.evaluate_script('[window.messageSpecMark, document.body.dataset.messageSpecMark]')

  it 'is counted at "Nachrichten", listed and read there, and never a row of the notifications' do
    ticket_row = unread_ticket_rows(recipient: ada, project: project, count: 1).first

    # Both sign in on quiet pages first: the test sign-in belongs to the next request.
    # Ada has her inbox open: one notification about a ticket, no message.
    sign_in ada
    visit inbox_path
    expect(page).to have_css(inbox_row(ticket_row))
    wait_for_streams
    expect_sidebar_counts(notifications: '1', messages: '')
    mark_page

    # Ben writes to Ada, from the "+" of the list of the conversations.
    Capybara.using_session(:ben) do
      page.driver.browser.manage.window.resize_to(1400, 900)
      sign_in ben
      visit list_path
      wait_for_stimulus('a[data-conversation-new]', 'lane-link')
      find('a[data-conversation-new]').click
      find("#conversation_recipient_#{ada.id}").check
      find_by_id('conversation_title').set('Messestand')
      find_by_id('conversation_body').set('Wer baut am Montag auf?')
      find('#new_conversation_form button[type="submit"]').click
      expect(page).to have_css(lane_title, text: 'Messestand', wait: 10)
    end
    conversation = Conversation.find_by!(title: 'Messestand')
    message_row = notification_about(conversation)
    expect(message_row.state).to eq('queued')
    send_broadcasts

    # Ada's open inbox: "Nachrichten" counts the conversation, "Mitteilungen" keeps its
    # number, and the list is the one it was. Nobody reloaded.
    expect_sidebar_counts(notifications: '1', messages: '1')
    expect(page).to have_css(inbox_row(ticket_row))
    expect(page).to have_no_css(inbox_row(message_row))
    expect(page_marks).to eq(%w[kept kept])

    # A fresh load of the inbox lists the ticket and no row of the message, and counts
    # one unread.
    visit inbox_path
    expect(page).to have_css(inbox_row(ticket_row))
    expect(page).to have_no_css(inbox_row(message_row))
    expect(page).to have_no_css('#inbox_master_list', text: 'Messestand')
    expect(find('#inbox_unread_count', visible: :all).text(:all)).to eq('1')
    expect_sidebar_counts(notifications: '1', messages: '1')

    # "Nachrichten" in the sidebar leads to the list, which shows the conversation unread.
    find("#sidebar a[href='#{list_path}']").click
    expect(page).to have_current_path(list_path)
    expect(page).to have_css("#{row(conversation)}[data-unread] [data-conversation-dot]")
    expect(page).to have_css("#{row(conversation)} [data-conversation-last]", text: 'Ben Schreiber: Wer baut am Montag auf?')

    # The row opens the conversation beside the list. Once the message stood on screen
    # the page books the read: the row is read, "Nachrichten" counts nothing, and
    # "Mitteilungen" still counts the ticket.
    wait_for_stimulus("#{row(conversation)} a", 'list-row')
    find("#{row(conversation)} a").click
    expect(page).to have_css(lane_title, text: 'Messestand')
    expect(page).to have_current_path(list_path(conversation: conversation.id))
    first_post = ConversationPost.find_by!(conversation_id: conversation.id)
    expect_said_shown(first_post)
    expect(page).to have_no_css("#{row(conversation)}[data-unread]", wait: 10)
    expect(page).to have_css("#{row(conversation)} a.selected-row")
    expect_sidebar_counts(notifications: '1', messages: '')
    expect(message_row.reload.state).to eq('read')
    expect(Conversation.find(conversation.id).read_position_of(ada)).to eq(first_post.position)
    expect(ticket_row.reload.state).to eq('queued')

    # The address of the row, as a mail carries it, leads into "Nachrichten" with the
    # conversation open beside the list.
    visit open_organisation_notification_path(organisation, message_row)
    expect(page).to have_current_path(list_path(conversation: conversation.id))
    expect(page).to have_css(lane_title, text: 'Messestand')
    expect(page).to have_css("#{row(conversation)} a.selected-row")
    expect_sidebar_counts(notifications: '1', messages: '')
  end

  # Below 1024 px the phone shell has no sidebar: the bottom bar says with a dot at
  # "Mehr" that a message is unread.
  describe 'on a phone' do
    let(:dot) { '.mobile-bottom-links [data-notification-count-listener-target="dot"]' }

    before do
      page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                            deviceScaleFactor: 1, mobile: true)
    end

    # The browser outlives the example: without this every later spec runs on a phone.
    after do
      page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
      page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: false)
    end

    it 'shows the dot at "Mehr" while the message is unread, and none once the conversation showed it' do
      result = Actors::StartConversation.call(organisation: organisation, current_user: ben,
                                              params: { title: 'Messestand', body: 'Wer baut am Montag auf?', recipient_ids: [ada.id] })
      expect(result).to be_success
      conversation = result.resource
      first_post = ConversationPost.find_by!(conversation_id: conversation.id)
      more = I18n.t('mobile.more')
      sign_in ada

      visit organisation_root_path(organisation)
      expect(page).to have_css('.mobile-bottom-links a', text: more, visible: true)
      expect(page).to have_css(dot, visible: true, count: 1)

      # The list of the conversations, and from its row the page of the conversation
      # (a phone has no lane). The dot stands until the page says what it showed.
      visit list_path
      expect(page).to have_current_path(list_path(viewport: 'mobile'))
      expect(page).to have_css(dot, visible: true, count: 1)
      find("#{row(conversation)} a").click
      expect(page).to have_current_path(organisation_conversation_path(organisation, conversation), ignore_query: true)
      expect(page).to have_css('[data-conversation-name]', text: 'Messestand')

      expect_said_shown(first_post)
      expect(notification_about(conversation).state).to eq('read')

      # The bar and its item are still there, the dot is in the page and out of sight,
      # without a reload and on the next page as well.
      expect(page).to have_css('.mobile-bottom-links a', text: more, visible: true)
      expect(page).to have_css(dot, visible: :all, count: 1)
      expect(page).to have_no_css(dot, visible: true)

      visit organisation_root_path(organisation)
      expect(page).to have_css('.mobile-bottom-links a', text: more, visible: true)
      expect(page).to have_css(dot, visible: :all, count: 1)
      expect(page).to have_no_css(dot, visible: true)
    end
  end
end
