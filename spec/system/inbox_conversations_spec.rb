# frozen_string_literal: true

require 'rails_helper'

# A conversation in the lane of an inbox, clicked for real at desktop width (the lane is
# hidden below 1024 px). What the request specs cannot click:
# * a row about a conversation opens the conversation beside the list; Enter answers
#   there, and once the conversation booked its read the row turns read in place
#   (inbox-row-refresh) with the count at "Ungelesen", without a reload of the page, in
#   the inbox of an organisation and above the organisations;
# * text typed in the lane is not lost without a question when another row would
#   replace it (lane-draft-guard): "no" keeps the lane and the text, "yes" moves on;
# * above the organisations "+ Nachricht" opens the form in the lane, "In" is chosen
#   first and loads the people of that organisation only, and the message goes to that
#   organisation's own route: the session stays in the organisation it was in;
# * a message written in another browser shows in the open lane by itself.
RSpec.describe 'Conversations in the lane of the inbox', :ci_guard, :conversations_on, type: :system, inbox_e2e: true do
  let(:organisation) { create(:organisation, name: 'Nordlicht GmbH') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }

  before do
    # The full-page renders repeat reads per row; not the scope of this spec.
    Prosopite.pause
    [ada, ben].each { |person| member_of(organisation, person) }
    # The newest message counts as shown after a moment on screen; a short one here.
    stub_const('ConversationsHelper::READ_AFTER_MS', 400)
    page.current_window.resize_to(1440, 900)
  end

  after { Prosopite.resume }

  # The display the lane holds (the conversation's own frame).
  def lane = '#ticket_pane #ticket_display_frame'

  def member_of(org, person)
    ActsAsTenant.with_tenant(org) do
      role = Role.find_by(organisation_id: org.id, title: Role::ACCOUNT_ADMIN_TITLE) || create(:admin_role, organisation: org)
      create(:membership, user: person, organisation: org, role: role, active: true)
    end
  end

  def start_conversation(author:, title:, body:, recipients:, org: organisation)
    ActsAsTenant.with_tenant(org) do
      result = Actors::StartConversation.call(organisation: org, current_user: author,
                                              params: { title: title, body: body, recipient_ids: recipients.map(&:id) })
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  # The row the writer of a conversation made for this reader.
  def row_of(user, conversation)
    ActsAsTenant.with_tenant(conversation.organisation) do
      Notification.find_by!(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id)
    end
  end

  def org_inbox_path
    organisation_notifications_path(organisation, state_filters: %w[read unread])
  end

  # The inbox of the organisation as a person sees it. In the test environment the
  # layout also mounts the notification dropdown (layouts/application.html.erb), whose
  # items carry the ids of this list's rows (notification_<id>) and stand before them in
  # the page: a stream that replaces a row by its id replaces the dropdown's copy, and
  # the row of the list stays as it was. No other environment draws that copy, so it is
  # taken out here.
  def visit_org_inbox
    visit org_inbox_path
    expect(page).to have_css('#inbox_master_list')
    page.execute_script("document.getElementById('test-notification-dropdown-mount')?.remove()")
  end

  # The row's id names one element of the page: the row of the list.
  def expect_row_id_once(row)
    expect(page.evaluate_script("document.querySelectorAll('[id=\"#{ActionView::RecordIdentifier.dom_id(row)}\"]').length")).to eq(1)
  end

  def row_css(row) = "[data-notification-item='#{row.id}']"

  def open_row(row)
    wait_for_stimulus("#{row_css(row)} a.inbox-row__link", 'inbox-master-item')
    find("#{row_css(row)} a.inbox-row__link").click
  end

  # Read in one step inside the browser: a post that arrives twice (with the reader's
  # own answer and with the live signal) is replaced in place.
  def shown_texts
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll('#conversation_posts [data-conversation-post-body]'))
           .map((body) => body.innerText.trim())
    JS
  end

  def reply_with(text)
    field = find_by_id('conversation_reply')
    field.set(text)
    field.send_keys(:enter)
  end

  # A reload, a Turbo visit included, takes both marks away: the window's on a reload,
  # the body's whenever the body is drawn again.
  def mark_page
    page.execute_script("window.inboxSpecMark = 'kept'; document.body.dataset.inboxSpecMark = 'kept'")
    expect(page_marks).to eq(%w[kept kept])
  end

  def page_marks
    page.evaluate_script('[window.inboxSpecMark, document.body.dataset.inboxSpecMark]')
  end

  # Every stream of the page is connected: no request of the page is still on its way
  # when the next test sign-in (which belongs to the next request) is made.
  def wait_for_streams
    page.document.synchronize do
      pending = page.evaluate_script("document.querySelectorAll('turbo-cable-stream-source:not([connected])').length")
      raise Capybara::ExpectationNotMet, "#{pending} streams are not connected yet" unless pending.zero?
    end
  end

  # Buffer the real server answer before releasing it. Waiting for the body
  # first models an answer that already arrived when the lane changed, even
  # if the controller later aborts the original fetch.
  def hold_answer(path, marker: false)
    page.execute_script(<<~JS, path, marker)
      const heldPath = arguments[0], mark = arguments[1]
      const originalFetch = window.fetch.bind(window)
      let release
      const gate = new Promise(resolve => { release = resolve })
      window.inboxAnswerReady = false
      window.releaseInboxAnswer = release
      window.fetch = (...args) => {
        if (new URL(args[0], window.location.href).pathname !== heldPath) return originalFetch(...args)
        window.fetch = originalFetch
        return originalFetch(...args).then(async response => {
          const body = await response.text()
          window.inboxAnswerReady = true
          await gate
          const sentinel = mark ? '<turbo-stream action="append" target="ticket_pane"><template><span id="held-answer-rendered"></span></template></turbo-stream>' : ''
          return new Response(body + sentinel, { status: response.status, headers: response.headers })
        })
      }
    JS
  end

  def wait_for_held_answer
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, 'the held answer is not ready' unless page.evaluate_script('window.inboxAnswerReady')
    end
  end

  def release_answer(marker: false)
    page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      window.releaseInboxAnswer()
      requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(done)))
    JS
    expect(page).to have_css('#held-answer-rendered', visible: :all) if marker
  end

  it 'opens an unread conversation row in the lane, answers with Enter, and the row turns read without a reload' do
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    row = row_of(ben, conversation)
    login_as(ben, scope: :user)

    visit_org_inbox
    # The row names the conversation and its last message, and it is unread.
    expect(page).to have_css("#{row_css(row)} .inbox-row--unread .inbox-row__title", text: 'Messestand')
    expect(page).to have_css("#{row_css(row)} .inbox-row__meta-text", text: 'Wer baut am Montag auf?')
    expect(page).to have_css('.layout.hide-content')
    expect_row_id_once(row)
    expect(find('#inbox_unread_count', visible: :all).text(:all)).to eq('1')
    mark_page

    open_row(row)

    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_css('.layout.show-content')
    expect(page).to have_css('#ticket_pane .inbox-lane-head__project', text: 'Nordlicht GmbH'.upcase)
    expect(page).to have_current_path(/notification=#{row.id}/)
    expect(page).to have_css("#{lane} turbo-cable-stream-source[connected]", visible: :all)
    expect(shown_texts).to eq(['Wer baut am Montag auf?'])

    # Enter sends the answer; it shows in the lane and the field is empty again.
    reply_with('Ich bin um acht da')
    expect(page).to have_css("#{lane} #conversation_posts [data-conversation-post]", count: 2)
    expect(shown_texts).to eq(['Wer baut am Montag auf?', 'Ich bin um acht da'])
    expect(find_by_id('conversation_reply').value).to eq('')

    # The conversation booked its read; the row of the list follows in place, and so does
    # the count at "Ungelesen" (review of PR 308, finding 4).
    expect(page).to have_no_css("#{row_css(row)} .inbox-row--unread", wait: 10)
    expect(page).to have_css("#{row_css(row)} .inbox-row .inbox-row__title", text: 'Messestand')
    expect(page).to have_css('#inbox_unread_count', exact_text: '', visible: :all)
    expect(row.reload.state).to eq('read')
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_current_path(/notification=#{row.id}/)
    expect(page_marks).to eq(%w[kept kept])
  end

  # Review round 5 (finding 2): Chrome sends a middle click as auxclick, never as click. A
  # narrow page has no lane, so the other tab gets the full view, not the lane's address
  # (which shows the list alone there), and this page stays as it is.
  it 'opens the full view in another tab on a middle click of a narrow page' do
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    row = row_of(ben, conversation)
    login_as(ben, scope: :user)
    page.current_window.resize_to(800, 900)

    visit_org_inbox
    wait_for_stimulus("#{row_css(row)} a.inbox-row__link", 'inbox-master-item')
    link = find("#{row_css(row)} a.inbox-row__link")
    other = window_opened_by do
      page.driver.browser.action.move_to(link.native).pointer_down(:middle).pointer_up(:middle).perform
    end

    within_window(other) { expect(page).to have_css('[data-conversation-name]', text: 'Messestand') }
    other.close
    expect(page).to have_current_path(org_inbox_path)
    expect(page).to have_no_css('[data-conversation-name]')
  end

  it 'asks before another row replaces a typed reply: "no" keeps lane and text, "yes" opens the other row' do
    first = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    second = start_conversation(author: ada, title: 'Katalog', body: 'Die Druckdaten sind da.', recipients: [ben])
    first_row = row_of(ben, first)
    second_row = row_of(ben, second)
    login_as(ben, scope: :user)

    visit_org_inbox
    expect(page).to have_css("#{row_css(second_row)} .inbox-row__title", text: 'Katalog')
    open_row(first_row)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_css("#{row_css(first_row)} .inbox-row.selected-row")

    field = find_by_id('conversation_reply')
    field.send_keys('Ein halber Gedanke')
    expect(field.value).to eq('Ein halber Gedanke')

    # These clicks open elsewhere. Exercise both real controllers, then
    # suppress only the browser's default action so no extra window is needed.
    wait_for_stimulus("#{row_css(second_row)} a.inbox-row__link", 'inbox-master-item')
    %w[metaKey ctrlKey shiftKey].each do |modifier|
      page.execute_script(<<~JS, "#{row_css(second_row)} a.inbox-row__link", modifier)
        window.addEventListener('click', event => event.preventDefault(), { once: true })
        document.querySelector(arguments[0]).dispatchEvent(new MouseEvent('click', {
          bubbles: true, cancelable: true, button: 0, [arguments[1]]: true
        }))
      JS
      expect(page).to have_current_path(/notification=#{first_row.id}/)
      expect(page).to have_css("#{row_css(first_row)} .inbox-row.selected-row")
      expect(page).to have_no_css("#{row_css(second_row)} .inbox-row.selected-row")
      expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
    end

    # The question is asked, in the words of the page.
    question = dismiss_confirm { find("#{row_css(second_row)} a.inbox-row__link").click }
    expect(question).to eq(I18n.t('views.organisations.notifications.pane.discard_draft'))

    # "No": the lane, the text and the address stay; the other row is not opened.
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
    expect(page).to have_current_path(/notification=#{first_row.id}/)
    expect(page).to have_css("#{row_css(first_row)} .inbox-row.selected-row")
    expect(page).to have_no_css("#{row_css(second_row)} .inbox-row.selected-row")
    expect(page).to have_no_css("#{lane} [data-lane-title]", text: 'Katalog')

    # "Yes": the other row opens, and its reply field is empty.
    accept_confirm(I18n.t('views.organisations.notifications.pane.discard_draft')) do
      find("#{row_css(second_row)} a.inbox-row__link").click
    end
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Katalog')
    expect(page).to have_current_path(/notification=#{second_row.id}/)
    expect(page).to have_css("#{row_css(second_row)} .inbox-row.selected-row")
    expect(page).to have_no_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(find_by_id('conversation_reply').value).to eq('')
  end

  # Review round 6 (finding 1): the answer to a send from the lane can be a page without the
  # lane (here the organisation picker of a membership that ended meanwhile). Turbo wrote
  # "Content missing" into the lane, and the typed text and title were gone without the
  # question. Now the lane keeps them and the answer is visited as a page, which asks.
  it 'keeps a typed message when the answer to a send has no lane, and asks before it leaves' do
    login_as(ben, scope: :user)
    visit_org_inbox
    wait_for_stimulus('a[data-inbox-new-message]', 'inbox-master-item')
    find('a[data-inbox-new-message]').click
    expect(page).to have_css('#ticket_pane #conversation_body')
    find("#conversation_recipient_#{ada.id}").check
    find_by_id('conversation_body').set('Ein langer Text, den ich nicht noch einmal schreiben will.')
    find_by_id('conversation_title').set('Wichtig')
    Membership.find_by(user: ben, organisation: organisation).update!(active: false)

    question = dismiss_confirm { find('#new_conversation_form button[type="submit"]').click }

    expect(question).to eq(I18n.t('views.organisations.notifications.pane.discard_draft'))
    expect(page).to have_current_path(organisation_notifications_path(organisation), ignore_query: true)
    expect(page).to have_no_css('#ticket_pane', text: 'Content missing')
    expect(find_by_id('conversation_body').value).to eq('Ein langer Text, den ich nicht noch einmal schreiben will.')
    expect(find_by_id('conversation_title').value).to eq('Wichtig')

    accept_confirm(question) { find('#new_conversation_form button[type="submit"]').click }
    expect(page).to have_current_path(select_organisation_path)
    expect(ActsAsTenant.without_tenant { Conversation.count }).to eq(0)
  end

  it 'asks before a status tab, Escape or the close button drop a typed reply, and "yes" discards it' do
    first = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    second = start_conversation(author: ada, title: 'Katalog', body: 'Die Druckdaten sind da.', recipients: [ben])
    first_row = row_of(ben, first)
    second_row = row_of(ben, second)
    login_as(ben, scope: :user)
    question = I18n.t('views.organisations.notifications.pane.discard_draft')

    visit_org_inbox
    open_row(first_row)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    find_by_id('conversation_reply').send_keys('Ein halber Gedanke')

    # A status tab is a visit of the whole page: it asks, and "no" keeps lane and text.
    tab = find('a[role="tab"]', text: I18n.t('views.organisations.notifications.filter.views.unread'))
    expect(dismiss_confirm { tab.click }).to eq(question)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
    expect(page).to have_current_path(/notification=#{first_row.id}/)

    # Escape shuts the lane: it asks, and "no" keeps it open.
    expect(dismiss_confirm { find_by_id('conversation_reply').send_keys(:escape) }).to eq(question)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand', visible: true)
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')

    # The way to the full view leaves past Turbo (target="_top"): it asks, and "no" stays.
    full_view = find('#ticket_pane a.inbox-lane-actions__open')
    expect(dismiss_confirm { full_view.click }).to eq(question)
    expect(page).to have_current_path(/notification=#{first_row.id}/)
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')

    # The close button: "yes" shuts the lane and discards the text, so the next row asks nothing.
    expect(accept_confirm { find('#ticket_pane [data-lane-close]').click }).to eq(question)
    expect(page).to have_no_current_path(/notification=/)
    find("#{row_css(second_row)} a.inbox-row__link").click
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Katalog')
    expect(find_by_id('conversation_reply').value).to eq('')
  end

  it 'asks before "Aktualisieren" of the banner reloads the page with a draft' do
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    row = row_of(ben, conversation)
    login_as(ben, scope: :user)
    question = I18n.t('views.organisations.notifications.pane.discard_draft')

    visit_org_inbox
    open_row(row)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    find_by_id('conversation_reply').send_keys('Ein halber Gedanke')

    # The banner that announces new rows, as the inbox draws it: its word loads this
    # address again, the whole page.
    banner = ApplicationController.render(partial: 'notifications/new_notifications_banner',
                                          locals: { id: 'new_notifications_banner' })
    page.execute_script('document.getElementById("new_notifications_banner").outerHTML = arguments[0]', banner)
    refresh = find('#new_notifications_banner a', text: I18n.t('views.organisations.notifications.new_banner.refresh'))
    expect(dismiss_confirm { refresh.click }).to eq(question)
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
  end

  it 'protects a draft from the real sidebar switcher and global search outside the inbox' do
    south = create(:organisation, name: 'Suedhang AG')
    member_of(south, ben)
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Hallo', recipients: [ben])
    login_as(ben, scope: :user)
    visit_org_inbox
    open_row(row_of(ben, conversation))
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    find_by_id('conversation_reply').set('Ein halber Gedanke')
    question = I18n.t('views.organisations.notifications.pane.discard_draft')

    find('#sidebar [data-sidebar-header] summary').click
    expect(dismiss_confirm { find("#sidebar a[data-switcher-org='#{south.id}']").click }).to eq(question)
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
    find('#sidebar [data-sidebar-header] summary').click

    find('#sidebar [data-action="search-overlay#open"]').click
    within('[data-search-overlay-target="panel"]') do
      fill_in 'power_search_query', with: 'Messestand'
      expect(dismiss_confirm { find('button[type="submit"]').click }).to eq(question)
    end
    find('[data-action="click->search-overlay#close"]').click
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')

    find('#sidebar [data-sidebar-header] summary').click
    expect(accept_confirm { find("#sidebar a[data-switcher-org='#{south.id}']").click }).to eq(question)
    expect(page).to have_css('#sidebar [data-sidebar-header] summary', text: 'Suedhang AG')
  end

  it 'ignores a delayed read refresh after opening another conversation' do
    first = start_conversation(author: ada, title: 'Erstes Gespraech', body: 'Hallo A', recipients: [ben])
    second = start_conversation(author: ada, title: 'Zweites Gespraech', body: 'Hallo B', recipients: [ben])
    first_row, second_row = [first, second].map { |conversation| row_of(ben, conversation) }
    login_as(ben, scope: :user)
    visit_org_inbox
    hold_answer(row_organisation_notification_path(organisation, first_row))
    open_row(first_row)
    wait_for_held_answer
    open_row(second_row)
    expect(page).to have_css("#{lane} [data-lane-title]", text: second.title)
    expect(page).to have_no_css("#{row_css(second_row)} .inbox-row--unread")
    release_answer
    expect(find('#ticket_pane #inbox_pane_status_pills')['data-notification-id']).to eq(second_row.id)
    expect(page).to have_css("#{lane} [data-lane-title]", text: second.title)
  end

  [false, true].each do |across_organisations|
    it "keeps the next reply with its visible recipients after a delayed reply#{' across organisations' if across_organisations}" do
      second_org = across_organisations ? create(:organisation, name: 'Suedhang AG') : organisation
      member_of(second_org, ben) if across_organisations
      cleo = create(:user, first_name: 'Cleo', last_name: 'Empfaengerin')
      member_of(second_org, cleo)
      first = start_conversation(author: ada, title: 'Erstes Gespraech', body: 'Hallo A', recipients: [ben])
      second = start_conversation(author: cleo, title: 'Zweites Gespraech', body: 'Hallo B', recipients: [ben], org: second_org)
      login_as(ben, scope: :user)
      visit_org_inbox
      if across_organisations
        visit all_inboxes_path(state_filters: %w[read unread])
        wait_for_inbox_live_at_rest
      end
      open_row(row_of(ben, first))
      expect(page).to have_css("#{lane} [data-lane-title]", text: first.title)
      hold_answer(organisation_conversation_posts_path(organisation, first), marker: true)
      reply_with('Antwort an Ada')
      wait_for_held_answer
      accept_confirm { open_row(row_of(ben, second)) }
      expect(page).to have_css("#{lane} [data-lane-title]", text: second.title)
      find_by_id('conversation_reply').set('Entwurf fuer Cleo')
      release_answer(marker: true)

      expect(find('#conversation_composer form')['action']).to end_with(organisation_conversation_posts_path(second_org, second))
      expect(shown_texts).to eq(['Hallo B'])
      expect(find_by_id('conversation_reply').value).to eq('Entwurf fuer Cleo')
      reply_with('Nur fuer Cleo')
      expect(page).to have_css('#conversation_posts [data-conversation-post-body]', text: 'Nur fuer Cleo')
      written = ActsAsTenant.with_tenant(second_org) { ConversationPost.find_by!(plain_text_version: 'Nur fuer Cleo') }
      expect(written.conversation_id).to eq(second.id)
      expect(ActsAsTenant.with_tenant(organisation) { ConversationPost.where(conversation_id: first.id, plain_text_version: 'Nur fuer Cleo').exists? }).to be(false)
    end
  end

  describe 'reopening a conversation' do
    [false, true].each do |refused|
      it "keeps a fresh draft after reopening the same conversation before #{refused ? 'a refused' : 'a successful'} reply arrives" do
        first = start_conversation(author: ada, title: 'Erstes Gespraech', body: 'Hallo A', recipients: [ben])
        second = start_conversation(author: ada, title: 'Zweites Gespraech', body: 'Hallo B', recipients: [ben])
        login_as(ben, scope: :user)
        visit_org_inbox
        open_row(row_of(ben, first))
        expect(page).to have_css("#{lane} [data-lane-title]", text: first.title)
        old_token = find('[data-conversation-view]')['data-conversation-view']
        hold_answer(organisation_conversation_posts_path(organisation, first), marker: true)
        if refused
          page.execute_script("document.querySelector('#conversation_composer form').requestSubmit()")
        else
          reply_with('Antwort aus der alten Ansicht')
        end
        wait_for_held_answer
        if refused
          open_row(row_of(ben, second))
        else
          accept_confirm { open_row(row_of(ben, second)) }
        end
        expect(page).to have_css("#{lane} [data-lane-title]", text: second.title)
        open_row(row_of(ben, first))
        expect(page).to have_css("#{lane} [data-lane-title]", text: first.title)
        expect(find('[data-conversation-view]')['data-conversation-view']).not_to eq(old_token)
        find_by_id('conversation_reply').set('Neuer Entwurf')
        release_answer(marker: true)
        expect(find_by_id('conversation_reply').value).to eq('Neuer Entwurf')
        expect(page).to have_no_css('#conversation-composer-error')
      end
    end
  end

  describe 'above the organisations' do
    let(:south) { create(:organisation, name: 'Suedhang AG') }
    # A member of the first organisation only.
    let(:dora) { create(:user, first_name: 'Dora', last_name: 'Nordmann') }
    # A member of the second organisation only.
    let(:cleo) { create(:user, first_name: 'Cleo', last_name: 'Suedberg') }

    before do
      member_of(organisation, dora)
      member_of(south, ben)
      member_of(south, cleo)
    end

    def compose_fields
      page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll('#ticket_pane #new_conversation_form :is(select, textarea, input:not([type="hidden"]))'))
             .map((field) => field.id)
      JS
    end

    # Review of PR 308 (finding 3): above the organisations the row stayed bold with "n neu"
    # until a click on "Aktualisieren"; the live signal only showed the banner.
    it 'turns the row read once the conversation in the lane booked its read, without the banner' do
      conversation = start_conversation(author: cleo, title: 'Lieferadresse', body: 'Ab Juni neu.', recipients: [ben], org: south)
      row = row_of(ben, conversation)
      login_as(ben, scope: :user)

      visit all_inboxes_path(state_filters: %w[read unread])
      page.execute_script("document.getElementById('test-notification-dropdown-mount')?.remove()")
      wait_for_inbox_live_at_rest
      expect(page).to have_css("#{row_css(row)} .inbox-row--unread .inbox-row__title", text: 'Lieferadresse')
      open_row(row)
      expect(page).to have_css("#{lane} [data-lane-title]", text: 'Lieferadresse')

      expect(page).to have_no_css("#{row_css(row)} .inbox-row--unread", wait: 10)
      expect(page).to have_css("#{row_css(row)} .inbox-row__title", text: 'Lieferadresse')
      expect(page).to have_css('#all_inboxes_banner.hidden', visible: :all)
      expect(page).to have_css("#{lane} [data-lane-title]", text: 'Lieferadresse')
      expect(row.reload.state).to eq('read')
      # The head of the lane follows the read (review round 6, finding 2).
      expect(page).to have_css('#ticket_pane #inbox_pane_status_pills button',
                               text: I18n.t('views.organisations.notifications.actions.mark_unread'))
    end

    it 'starts a conversation in the second organisation from the lane, and the session stays in the first' do
      prompt = I18n.t('views.organisations.conversations.new.in_prompt')
      submit = I18n.t('views.organisations.conversations.new.submit')
      login_as(ben, scope: :user)

      # The session works in the first organisation.
      visit org_inbox_path
      expect(page).to have_css('#sidebar [data-sidebar-header] summary', text: 'Nordlicht GmbH')

      visit all_inboxes_path(state_filters: %w[read unread])
      wait_for_inbox_live_at_rest
      wait_for_stimulus('a[data-inbox-new-message]', 'inbox-master-item')
      find('a[data-inbox-new-message]').click

      expect(page).to have_css('#ticket_pane #new_conversation_form')
      expect(page).to have_css('.layout.show-content')
      expect(page).to have_current_path(%r{\A/inbox\?.*new=conversation})
      # "In" comes first, and nothing is chosen: no people, "Senden" waits.
      expect(compose_fields).to eq(%w[conversation_in conversation_body conversation_title])
      expect(page).to have_select('conversation_in', selected: prompt, options: [prompt, 'Nordlicht GmbH', 'Suedhang AG'])
      expect(find_by_id('conversation_in').value).to eq('')
      within('#new_conversation_form') { expect(page).to have_button(submit, disabled: true) }
      expect(page).to have_css('#new_conversation_form turbo-frame#conversation_recipients', visible: :all)
      expect(page).to have_no_css('#conversation_recipients input[type="checkbox"]')

      # The first organisation offers its member, and not the member of the second.
      select 'Nordlicht GmbH', from: 'conversation_in'
      expect(page).to have_css("#conversation_recipient_#{dora.id}")
      expect(page).to have_no_css("#conversation_recipient_#{cleo.id}")

      # The second organisation offers its member, and not the member of the first.
      select 'Suedhang AG', from: 'conversation_in'
      expect(page).to have_css("#conversation_recipient_#{cleo.id}")
      expect(page).to have_no_css("#conversation_recipient_#{dora.id}")
      within('#new_conversation_form') { expect(page).to have_button(submit, disabled: false) }

      fill_in 'conversation_body', with: 'Ab Juni gilt die neue Lieferadresse.'
      fill_in 'conversation_title', with: 'Lieferadresse'
      check "conversation_recipient_#{cleo.id}"
      within('#new_conversation_form') { click_button submit }

      # The lane shows the new conversation, and the address names it.
      expect(page).to have_css("#{lane} [data-lane-title]", text: 'Lieferadresse')
      expect(shown_texts).to eq(['Ab Juni gilt die neue Lieferadresse.'])
      started, people = ActsAsTenant.with_tenant(south) do
        found = Conversation.find_by!(title: 'Lieferadresse')
        [found, found.people.map(&:id)]
      end
      expect(people).to contain_exactly(ben.id, cleo.id)
      expect(page).to have_current_path(%r{\A/inbox\?.*conversation=#{started.id}})
      expect(page).to have_css('#ticket_pane .inbox-lane-head__project', text: 'Suedhang AG'.upcase)

      # The session never left the first organisation.
      # The help restores the session's organisation (HelpController); its header names it.
      visit help_path
      expect(page).to have_css('#sidebar [data-sidebar-header] summary', text: 'Nordlicht GmbH')
      expect(page).to have_no_css('#sidebar [data-sidebar-header] summary', text: 'Suedhang AG')
    end
    # The switch of one organisation (organisations.conversations_enabled), the variable
    # unset: south is switched on, Nordlicht is not. Above the organisations "+ Nachricht"
    # stands, "In" names south alone, and the message goes out there.
    it 'starts a conversation in the one organisation that is switched on, the variable unset' do
      switch_conversations(on: false)
      south.update!(conversations_enabled: true)
      submit = I18n.t('views.organisations.conversations.new.submit')
      login_as(ben, scope: :user)

      visit all_inboxes_path(state_filters: %w[read unread])
      wait_for_inbox_live_at_rest
      wait_for_stimulus('a[data-inbox-new-message]', 'inbox-master-item')
      find('a[data-inbox-new-message]').click

      expect(page).to have_css('#ticket_pane #new_conversation_form')
      expect(page).to have_css('#ticket_pane #new_conversation_form', text: 'Suedhang AG')
      expect(page).to have_no_css('#ticket_pane #new_conversation_form', text: 'Nordlicht GmbH')
      expect(page).to have_no_select('conversation_in')
      expect(page).to have_css("#conversation_recipient_#{cleo.id}")
      expect(page).to have_no_css("#conversation_recipient_#{dora.id}")

      fill_in 'conversation_body', with: 'Ab Juni gilt die neue Lieferadresse.'
      fill_in 'conversation_title', with: 'Lieferadresse'
      check "conversation_recipient_#{cleo.id}"
      within('#new_conversation_form') { click_button submit }

      expect(page).to have_css("#{lane} [data-lane-title]", text: 'Lieferadresse')
      expect(shown_texts).to eq(['Ab Juni gilt die neue Lieferadresse.'])
      started = ActsAsTenant.with_tenant(south) { Conversation.find_by!(title: 'Lieferadresse') }
      expect(page).to have_current_path(%r{\A/inbox\?.*conversation=#{started.id}})
    end
  end

  it 'shows a message written in another browser in the open lane, without a reload' do
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    row = row_of(ben, conversation)

    # Both sign in on quiet pages first: the test sign-in belongs to the next request.
    login_as(ben, scope: :user)
    visit organisation_conversations_path(organisation)
    expect(page).to have_css("[data-conversation-row='#{conversation.id}']")
    wait_for_streams
    Capybara.using_session(:ada) do
      page.current_window.resize_to(1440, 900)
      login_as(ada, scope: :user)
      visit organisation_conversations_path(organisation)
      expect(page).to have_css("[data-conversation-row='#{conversation.id}']")
      wait_for_streams
    end

    visit_org_inbox
    mark_page
    open_row(row)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_css("#{lane} turbo-cable-stream-source[connected]", visible: :all)
    expect(shown_texts).to eq(['Wer baut am Montag auf?'])

    Capybara.using_session(:ada) do
      visit organisation_conversation_path(organisation, conversation)
      expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
      reply_with('Ich bringe den Akkuschrauber mit')
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
    end

    expect(page).to have_css("#{lane} #conversation_posts [data-conversation-post]", count: 2)
    expect(shown_texts).to eq(['Wer baut am Montag auf?', 'Ich bringe den Akkuschrauber mit'])
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_current_path(/notification=#{row.id}/)
    expect(page_marks).to eq(%w[kept kept])
  end
end
