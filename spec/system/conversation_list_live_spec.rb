# frozen_string_literal: true

require 'rails_helper'

# With two browsers: somebody has the list of the conversations open, and a
# colleague writes. The count at "Nachrichten" follows by itself (a broadcast
# of two numbers), and the open list follows the count: it asks the server for
# its rows again (conversation-list-live, GET ?live=1) and puts them in the
# place of the ones it shows.
#
# What the browser adds to the request spec (the answer, the session, the
# buckets: spec/requests/conversation_list_live_spec.rb) and to the node tests
# (when it asks: spec/javascript/lib/conversation_list_live.test.js):
# * the real count event reaches the list, and the rows change without a reload;
# * a row the answer brought opens its conversation like any other, and the
#   answer of a read still finds it;
# * a hidden tab sends nothing, and exactly one request when it is shown again;
# * the lane beside the list, a draft in it, its caret and its scroll position
#   are not touched, and the open row keeps its mark;
# * the reader's own reply in the lane, which changes no count, still moves
#   its row to the top;
# * a list drawn with unread conversations asks nothing until the number moves.
#
# The broadcast of the count is a job (Notifications::BroadcastService). The
# examples hold the jobs on the test adapter and run the broadcasts once the
# write is done, as the worker would.
RSpec.describe 'The open list of conversations follows what others write', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:unread_one) { I18n.t('views.organisations.conversations.index.unread', count: 1) }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    Prosopite.pause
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

  def list_path(**lane) = organisation_conversations_path(organisation, **lane)
  def row(conversation) = "#conversation_row_#{conversation.id}"
  def lane_title = '#ticket_pane #ticket_display_frame [data-lane-title]'
  def live = "[data-controller~='conversation-list-live']"

  def start(author, recipient, title:, body:)
    result = Actors::StartConversation.call(organisation: organisation, current_user: author,
                                            params: { title: title, body: body, recipient_ids: [recipient.id] })
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  def write(author, conversation, body)
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                             current_user: author)
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  # Everything in the conversation is read by this person.
  def read_all(user, conversation)
    newest = ConversationPost.where(conversation_id: conversation.id).in_order.last
    result = Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: user,
                                               up_to: newest.id)
    raise(result.errors.to_s) unless result.success?
  end

  # The broadcasts a write enqueued (the count of the navigation among them),
  # sent now, as the worker would send them.
  def send_broadcasts
    perform_enqueued_jobs(only: [Turbo::Streams::BroadcastJob, Turbo::Streams::ActionBroadcastJob])
  end

  # The list is on the page with its script, and every stream of the page is
  # connected: a broadcast sent from here on reaches it.
  def expect_list_listening
    wait_for_stimulus(live, 'conversation-list-live')
    page.document.synchronize do
      pending = page.evaluate_script("document.querySelectorAll('turbo-cable-stream-source:not([connected])').length")
      raise Capybara::ExpectationNotMet, "#{pending} streams are not connected yet" unless pending.zero?
    end
  end

  def shown_rows = page.all('[data-conversation-row]').map { |each_row| each_row['data-conversation-row'] }

  # How many times the list asked for its rows again, counted by its script.
  def asked = find(live)['data-conversation-list-live-asked'].to_i

  def expect_asked(times)
    expect(page).to have_css("#{live}[data-conversation-list-live-asked='#{times}']")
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

  def expect_messages_count(text)
    page.document.synchronize(10) do
      shown = sidebar_count('nav_messages_count')
      shown == text or raise Capybara::ExpectationNotMet, "\"Nachrichten\" shows #{shown.inspect}, not #{text.inspect}"
    end
  end

  # A reload, a Turbo visit included, takes both marks away.
  def mark_page
    page.execute_script("window.listSpecMark = 'kept'; document.body.dataset.listSpecMark = 'kept'")
  end

  def page_marks = page.evaluate_script('[window.listSpecMark, document.body.dataset.listSpecMark]')

  # Chrome keeps a tab of the test visible. The page is told it is hidden the
  # way the browser tells it: the state, then the event.
  def hide_the_tab
    page.execute_script(<<~JS)
      window.listSpecHidden = true
      Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => (window.listSpecHidden ? 'hidden' : 'visible') })
      document.dispatchEvent(new Event('visibilitychange'))
    JS
  end

  def show_the_tab
    page.execute_script("window.listSpecHidden = false; document.dispatchEvent(new Event('visibilitychange'))")
  end

  def open_row(conversation)
    wait_for_stimulus("#{row(conversation)} a", 'list-row')
    find("#{row(conversation)} a").click
  end

  it 'shows a conversation a colleague starts, on top, with the count, and the new row opens and is read like any other' do
    # Both sign in on quiet pages first: the test sign-in belongs to the next request.
    sign_in ben
    visit list_path
    expect(page).to have_css('[data-conversation-empty]')
    expect_list_listening
    expect_messages_count('')
    mark_page

    Capybara.using_session(:ada) do
      page.driver.browser.manage.window.resize_to(1400, 900)
      sign_in ada
      visit list_path
      wait_for_stimulus('a[data-conversation-new]', 'lane-link')
      find('a[data-conversation-new]').click
      find("#conversation_recipient_#{ben.id}").check
      find_by_id('conversation_title').set('Budget Nord')
      find_by_id('conversation_body').set('Guten Morgen Ben')
      find('#new_conversation_form button[type="submit"]').click
      expect(page).to have_css(lane_title, text: 'Budget Nord', wait: 10)
    end
    started = Conversation.find_by!(title: 'Budget Nord')
    send_broadcasts

    # Ben's page: the count goes from none to 1, and the list shows the row.
    expect_messages_count('1')
    expect(page).to have_css("#{row(started)}[data-unread] [data-conversation-dot]")
    expect(page).to have_no_css('[data-conversation-empty]')
    expect(page).to have_css("#{row(started)} [data-conversation-unread]", text: unread_one)
    expect(page).to have_css("#{row(started)} [data-conversation-last]", text: 'Ada Autorin: Guten Morgen Ben')
    expect(shown_rows).to eq([started.id])
    expect_asked(1)
    # Nobody reloaded: the page and its address are the ones Ben opened.
    expect(page_marks).to eq(%w[kept kept])
    expect(page).to have_current_path(list_path)

    # The row came with the answer. It opens its conversation beside the list,
    # and the read of what the lane showed finds the row: the dot and the count go.
    open_row(started)
    expect(page).to have_css(lane_title, text: 'Budget Nord')
    expect(page).to have_current_path(list_path(conversation: started.id))
    expect(page).to have_css("#{row(started)} a.selected-row")
    expect(page).to have_no_css("#{row(started)} [data-conversation-unread]", wait: 10)
    expect(page).to have_no_css("#{row(started)}[data-unread]")
    expect_messages_count('')
    expect(page).to have_css("#{row(started)} a.selected-row")
    expect(page_marks).to eq(%w[kept kept])
  end

  it 'moves a conversation that was read to the top, with its count, when a colleague writes in it' do
    older = start(ada, ben, title: 'Messestand', body: 'Wer baut am Montag auf?')
    newer = start(ada, ben, title: 'Katalog', body: 'Die Druckdaten sind da.')
    [older, newer].each { |conversation| read_all(ben, conversation) }
    send_broadcasts

    sign_in ben
    visit list_path
    expect(shown_rows).to eq([newer.id, older.id])
    expect(page).to have_no_css('[data-conversation-unread]')
    expect_list_listening
    expect_messages_count('')
    mark_page

    Capybara.using_session(:ada) do
      page.driver.browser.manage.window.resize_to(1400, 900)
      sign_in ada
      visit organisation_conversation_path(organisation, older)
      # Enter sends only once the reply field's script is connected; before
      # that it is a new line in the field.
      wait_for_stimulus('#conversation_composer form', 'neo-chat-composer')
      field = find_by_id('conversation_reply')
      field.set('Ich bringe den Akkuschrauber mit')
      field.send_keys(:enter)
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
    end
    send_broadcasts

    expect_messages_count('1')
    expect(page).to have_css("#{row(older)} [data-conversation-unread]", text: unread_one)
    expect(shown_rows).to eq([older.id, newer.id])
    expect(page).to have_css("#{row(older)} [data-conversation-last]", text: 'Ada Autorin: Ich bringe den Akkuschrauber mit')
    expect(page).to have_no_css("#{row(newer)} [data-conversation-unread]")
    expect_asked(1)
    expect(page_marks).to eq(%w[kept kept])
  end

  it 'sends nothing while the tab is hidden, and exactly one request when it is shown again' do
    first = start(ada, ben, title: 'Messestand', body: 'Wer baut am Montag auf?')
    read_all(ben, first)
    send_broadcasts

    sign_in ben
    visit list_path
    expect(shown_rows).to eq([first.id])
    expect_list_listening
    expect_messages_count('')

    hide_the_tab
    second = start(ada, ben, title: 'Katalog', body: 'Die Druckdaten sind da.')
    send_broadcasts
    write(ada, first, 'Und wer bringt die Leiter?')
    send_broadcasts

    # Both broadcasts reached the page: the count says two conversations. The
    # list has asked nothing and shows what it showed.
    expect_messages_count('2')
    expect(page).to have_no_css("#{live}[data-conversation-list-live-asked]")
    expect(asked).to eq(0)
    expect(shown_rows).to eq([first.id])
    expect(page).to have_no_css('[data-conversation-unread]')

    show_the_tab

    # One request brings both changes.
    expect(page).to have_css("#{row(second)} [data-conversation-unread]", text: unread_one)
    expect(page).to have_css("#{row(first)} [data-conversation-unread]", text: unread_one)
    expect(shown_rows).to eq([first.id, second.id])
    expect(asked).to eq(1)
  end

  it 'leaves the lane, a draft in it, its caret and its scroll position alone, and the open row keeps its mark' do
    first = start(ada, ben, title: 'Messestand', body: 'Wer baut am Montag auf?')
    # More than a window of messages, so the lane scrolls.
    Array.new(12) { |index| write(ada, first, "Nachricht #{index + 1}: #{'ein langer Satz ' * 40}") }
    second = start(ada, ben, title: 'Katalog', body: 'Die Druckdaten sind da.')
    [first, second].each { |conversation| read_all(ben, conversation) }
    send_broadcasts

    sign_in ben
    visit list_path
    expect(shown_rows).to eq([second.id, first.id])
    open_row(first)
    expect(page).to have_css(lane_title, text: 'Messestand')
    expect(page).to have_css("#{row(first)} a.selected-row")
    expect_list_listening
    expect_messages_count('')

    # A draft with the caret in the middle of it, in a lane scrolled away from
    # where it opened. The nodes are marked: a lane drawn again would be others.
    field = find_by_id('conversation_reply')
    field.send_keys('Ein halber Gedanke')
    before = page.evaluate_script(<<~JS)
      (() => {
        const field = document.getElementById('conversation_reply')
        field.setSelectionRange(4, 9)
        field.listSpecNode = 'kept'
        document.getElementById('ticket_pane').listSpecNode = 'kept'
        let box = document.getElementById('conversation_posts')
        while (box && !(box.scrollHeight > box.clientHeight + 40 && /auto|scroll/.test(getComputedStyle(box).overflowY))) box = box.parentElement
        if (!box) return null
        box.scrollTop = Math.floor((box.scrollHeight - box.clientHeight) / 2)
        window.listSpecBox = box
        return { scroll: box.scrollTop, scrolls: box.scrollHeight - box.clientHeight }
      })()
    JS
    expect(before).not_to be_nil
    expect(before['scroll']).to be > 60
    mark_page

    write(ada, second, 'Bitte bis Freitag freigeben.')
    send_broadcasts

    # The list followed: the other conversation is unread, and it asked once.
    expect_messages_count('1')
    expect(page).to have_css("#{row(second)} [data-conversation-unread]", text: unread_one)
    expect(page).to have_css("#{row(second)} [data-conversation-last]", text: 'Ada Autorin: Bitte bis Freitag freigeben.')
    expect_asked(1)

    # The lane is the one that stood there, with the draft as it was typed.
    after = page.evaluate_script(<<~JS)
      (() => {
        const field = document.getElementById('conversation_reply')
        return {
          field: field.listSpecNode, lane: document.getElementById('ticket_pane').listSpecNode,
          value: field.value, focused: document.activeElement === field,
          caret: [field.selectionStart, field.selectionEnd], scroll: window.listSpecBox.scrollTop,
          box: document.contains(window.listSpecBox)
        }
      })()
    JS
    expect(after).to eq('field' => 'kept', 'lane' => 'kept', 'value' => 'Ein halber Gedanke', 'focused' => true,
                        'caret' => [4, 9], 'scroll' => before['scroll'], 'box' => true)
    expect(page).to have_css(lane_title, text: 'Messestand')
    expect(page).to have_current_path(list_path(conversation: first.id))
    # The open row is marked again by its opener, from the address.
    expect(page).to have_css("#{row(first)} a.selected-row")
    expect(page).to have_no_css("#{row(second)} a.selected-row")
    expect(page_marks).to eq(%w[kept kept])
  end
  # Somebody's own reply is unread for nobody on their page: no count changes,
  # so no signal says that the row of that conversation now leads the list and
  # ends with what they wrote. The list hears the reply end and asks once.
  it 'moves the conversation the reader answers in the lane to the top, with what they wrote' do
    older = start(ada, ben, title: 'Messestand', body: 'Wer baut am Montag auf?')
    newer = start(ada, ben, title: 'Katalog', body: 'Die Druckdaten sind da.')
    [older, newer].each { |conversation| read_all(ben, conversation) }
    older.update_columns(last_post_at: 20.minutes.ago)
    newer.update_columns(last_post_at: 10.minutes.ago)
    send_broadcasts

    sign_in ben
    visit list_path
    expect(shown_rows).to eq([newer.id, older.id])
    open_row(older)
    expect(page).to have_css(lane_title, text: 'Messestand')
    expect_list_listening
    mark_page

    wait_for_stimulus('#conversation_composer form', 'neo-chat-composer')
    field = find_by_id('conversation_reply')
    field.set('Ich bringe die Leiter mit')
    field.send_keys(:enter)
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)

    own_line = I18n.t('views.organisations.notifications.item.conversation_last_line',
                      author: I18n.t('views.organisations.conversations.shared.you'), text: 'Ich bringe die Leiter mit')
    expect(page).to have_css("#{row(older)} [data-conversation-last]", text: own_line)
    page.document.synchronize do
      shown_rows == [older.id, newer.id] or raise Capybara::ExpectationNotMet, "the rows are #{shown_rows.inspect}"
    end
    expect_asked(1)
    # The lane, the mark of its row and the page are the ones the reader had.
    expect(page).to have_css(lane_title, text: 'Messestand')
    expect(page).to have_css("#{row(older)} a.selected-row")
    expect(page).to have_current_path(list_path(conversation: older.id))
    expect(page_marks).to eq(%w[kept kept])
  end

  # The number the list knows at the start is the one its rows were drawn with,
  # written by the page. The navigation says its numbers when the page connects:
  # a list that knew another one would ask at once, on every page with something
  # unread. Two notifications about tickets are unread beside the conversation:
  # the number of the list is the one at "Nachrichten", not everything unread.
  it 'asks nothing for the unread conversations it was drawn with, and once when another one comes' do
    first = start(ada, ben, title: 'Messestand', body: 'Wer baut am Montag auf?')
    unread_ticket_rows(recipient: ben, project: create(:project, organisation: organisation), count: 2)
    send_broadcasts

    sign_in ben
    visit list_path
    expect_list_listening
    expect_messages_count('1')
    expect(shown_rows).to eq([first.id])
    expect(find(live)['data-conversation-list-live-messages-value']).to eq('1')
    expect(asked).to eq(0)

    second = start(ada, ben, title: 'Katalog', body: 'Die Druckdaten sind da.')
    send_broadcasts

    expect_messages_count('2')
    expect(page).to have_css(row(second))
    expect_asked(1)
    expect(shown_rows).to contain_exactly(first.id, second.id)
  end
end
