# frozen_string_literal: true

require 'rails_helper'

# A conversation in the lane beside the list of the conversations ("Nachrichten"), clicked
# for real at desktop width (the lane is hidden below 1024 px). Until conversations got a
# place of their own they stood in the lane of an inbox, and these examples were written
# there. The lane is the same one (its frames, the partial of the conversation, the draft
# guard of the page), so what they pin is pinned here, where a conversation opens now:
# * Enter answers in the lane, the row follows the read, and nothing reloads the page;
# * text typed in the lane is not lost without a question (lane-draft-guard): Escape, the
#   way to the full view, the close button, the sidebar switcher, the global search and
#   an answer of the server that has no lane all ask, "no" keeps the lane and the text;
# * a click with a modifier key opens elsewhere and leaves the lane as it is;
# * a late answer writes nothing into a lane that shows another conversation by then, or
#   the same one opened again (the token of an opening, conversation_view);
# * a message written in another browser shows in the open lane by itself.
# What the list itself does (a row opens beside it, the count at "Nachrichten", the "+",
# the question before another row replaces a draft) is spec/system/conversations_spec.rb,
# "the list with its lane".
RSpec.describe 'Conversations in the lane of the list of the conversations', :ci_guard, :conversations_on, type: :system, inbox_e2e: true do
  let(:organisation) { create(:organisation, name: 'Nordlicht GmbH') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:question) { I18n.t('views.organisations.notifications.pane.discard_draft') }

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

  # The row of the notifications the writer of a conversation made for this reader.
  def row_of(user, conversation)
    ActsAsTenant.with_tenant(conversation.organisation) do
      Notification.find_by!(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id)
    end
  end

  def list_path(**lane) = organisation_conversations_path(organisation, **lane)
  def row(conversation) = "#conversation_row_#{conversation.id}"

  # The one element the list draws again when it asks for its rows (conversation-list-live).
  def list_rows = '[data-conversation-list-live-target~="list"]'

  def visit_list
    visit list_path
    expect(page).to have_css('.conversations-page')
  end

  # The opener of the row writes the address. Until it is connected Turbo follows the
  # link into the frame of the lane itself, and the address stays the list's.
  def open_row(conversation)
    wait_for_stimulus("#{row(conversation)} a", 'list-row')
    find("#{row(conversation)} a").click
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
    page.execute_script("window.laneSpecMark = 'kept'; document.body.dataset.laneSpecMark = 'kept'")
    expect(page_marks).to eq(%w[kept kept])
  end

  def page_marks
    page.evaluate_script('[window.laneSpecMark, document.body.dataset.laneSpecMark]')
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
      window.laneAnswerReady = false
      window.releaseLaneAnswer = release
      window.fetch = (...args) => {
        if (new URL(args[0], window.location.href).pathname !== heldPath) return originalFetch(...args)
        window.fetch = originalFetch
        return originalFetch(...args).then(async response => {
          const body = await response.text()
          window.laneAnswerReady = true
          await gate
          const sentinel = mark ? '<turbo-stream action="append" target="ticket_pane"><template><span id="held-answer-rendered"></span></template></turbo-stream>' : ''
          return new Response(body + sentinel, { status: response.status, headers: response.headers })
        })
      }
    JS
  end

  def wait_for_held_answer
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, 'the held answer is not ready' unless page.evaluate_script('window.laneAnswerReady')
    end
  end

  def release_answer(marker: false)
    page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      window.releaseLaneAnswer()
      requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(done)))
    JS
    expect(page).to have_css('#held-answer-rendered', visible: :all) if marker
  end

  it 'opens an unread conversation in the lane, answers with Enter, and the row turns read without a reload' do
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    login_as(ben, scope: :user)

    visit_list
    expect(page).to have_css("#{row(conversation)}[data-unread]", text: 'Messestand')
    expect(page).to have_css('.layout.hide-content')
    mark_page

    open_row(conversation)

    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_css('.layout.show-content')
    expect(page).to have_css('#ticket_pane .inbox-lane-head__project', text: 'Nordlicht GmbH'.upcase)
    expect(page).to have_current_path(list_path(conversation: conversation.id))
    expect(page).to have_css("#{lane} turbo-cable-stream-source[connected]", visible: :all)
    expect(shown_texts).to eq(['Wer baut am Montag auf?'])

    # Enter sends the answer; it shows in the lane and the field is empty again.
    reply_with('Ich bin um acht da')
    expect(page).to have_css("#{lane} #conversation_posts [data-conversation-post]", count: 2)
    expect(shown_texts).to eq(['Wer baut am Montag auf?', 'Ich bin um acht da'])
    expect(find_by_id('conversation_reply').value).to eq('')

    # The conversation booked its read; the row of the list follows in place.
    expect(page).to have_no_css("#{row(conversation)}[data-unread]", wait: 10)
    expect(page).to have_css("#{row(conversation)} a.selected-row")
    expect(row_of(ben, conversation).state).to eq('read')
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_current_path(list_path(conversation: conversation.id))
    expect(page_marks).to eq(%w[kept kept])
  end

  # A click with a modifier key opens elsewhere: this page keeps its lane, the mark of
  # the open row and the typed text, and asks nothing. (The question before a plain
  # click replaces a draft is spec/system/conversations_spec.rb.)
  it 'leaves the lane, the open row and a typed reply alone when another row is clicked with a modifier key' do
    first = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    second = start_conversation(author: ada, title: 'Katalog', body: 'Die Druckdaten sind da.', recipients: [ben])
    login_as(ben, scope: :user)

    visit_list
    expect(page).to have_css(row(second), text: 'Katalog')
    open_row(first)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(page).to have_css("#{row(first)} a.selected-row")

    field = find_by_id('conversation_reply')
    field.send_keys('Ein halber Gedanke')
    expect(field.value).to eq('Ein halber Gedanke')

    # Exercise the real controllers, then suppress only the browser's default action so
    # no extra window is needed.
    wait_for_stimulus("#{row(second)} a", 'list-row')
    %w[metaKey ctrlKey shiftKey].each do |modifier|
      page.execute_script(<<~JS, "#{row(second)} a", modifier)
        window.addEventListener('click', event => event.preventDefault(), { once: true })
        document.querySelector(arguments[0]).dispatchEvent(new MouseEvent('click', {
          bubbles: true, cancelable: true, button: 0, [arguments[1]]: true
        }))
      JS
      expect(page).to have_current_path(list_path(conversation: first.id))
      expect(page).to have_css("#{row(first)} a.selected-row")
      expect(page).to have_no_css("#{row(second)} a.selected-row")
      expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
      expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
    end
  end

  # The answer to a reply sent from the lane can be a page without the frame of the
  # conversation (here the organisation picker of a membership that ended meanwhile).
  # Turbo would write "Content missing" into the frame, and the typed text would be gone
  # without the question. The frame keeps it and the answer is visited as a page, which
  # asks. (The form that starts a conversation is sent to the whole page here, not into
  # the lane: its answer is a visit from the start.)
  it 'keeps a typed reply when the answer to a send has no lane, and asks before it leaves' do
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    first_post = ActsAsTenant.with_tenant(organisation) { ConversationPost.find_by!(conversation_id: conversation.id) }
    login_as(ben, scope: :user)
    visit_list
    page.execute_script("document.querySelector(arguments[0]).dataset.laneSpecDrawn = 'first'", list_rows)
    expect(page).to have_css("#{list_rows}[data-lane-spec-drawn]")
    open_row(conversation)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    # The page has said what it showed, and the list has drawn its rows again for the
    # count that followed: from here on the page sends nothing by itself. (A request of
    # its own that met the ended membership would make the page leave, as a visit does.)
    expect(page).to have_css("[data-controller~='conversation-read'][data-conversation-read-read-value='#{first_post.id}']", wait: 10)
    expect(page).to have_no_css("#{list_rows}[data-lane-spec-drawn]", wait: 10)
    expect(page).to have_css("#{list_rows} #{row(conversation)}")
    Membership.find_by(user: ben, organisation: organisation).update!(active: false)

    field = find_by_id('conversation_reply')
    field.set('Ein langer Text, den ich nicht noch einmal schreiben will.')
    asked = dismiss_confirm { field.send_keys(:enter) }

    expect(asked).to eq(question)
    expect(page).to have_current_path(list_path(conversation: conversation.id))
    expect(page).to have_no_css('#ticket_pane', text: 'Content missing')
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    expect(find_by_id('conversation_reply').value).to eq('Ein langer Text, den ich nicht noch einmal schreiben will.')

    accept_confirm(question) { find_by_id('conversation_reply').send_keys(:enter) }
    expect(page).to have_current_path(select_organisation_path)
    expect(ActsAsTenant.with_tenant(organisation) { ConversationPost.where(conversation_id: conversation.id).count }).to eq(1)
  end

  it 'asks before Escape, the way to the full view or the close button drop a typed reply, and "yes" discards it' do
    first = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])
    second = start_conversation(author: ada, title: 'Katalog', body: 'Die Druckdaten sind da.', recipients: [ben])
    login_as(ben, scope: :user)

    visit_list
    open_row(first)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    find_by_id('conversation_reply').send_keys('Ein halber Gedanke')

    # Escape shuts the lane: it asks, and "no" keeps it open.
    expect(dismiss_confirm { find_by_id('conversation_reply').send_keys(:escape) }).to eq(question)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand', visible: true)
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')
    expect(page).to have_current_path(list_path(conversation: first.id))

    # The way to the full view leaves past Turbo (target="_top"): it asks, and "no" stays.
    full_view = find('#ticket_pane a.inbox-lane-actions__open')
    expect(dismiss_confirm { full_view.click }).to eq(question)
    expect(page).to have_current_path(list_path(conversation: first.id))
    expect(find_by_id('conversation_reply').value).to eq('Ein halber Gedanke')

    # The close button: "yes" shuts the lane and discards the text, so the next row asks nothing.
    expect(accept_confirm { find('#ticket_pane [data-lane-close]').click }).to eq(question)
    expect(page).to have_current_path(list_path)
    find("#{row(second)} a").click
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Katalog')
    expect(find_by_id('conversation_reply').value).to eq('')
  end

  it 'protects a draft from the sidebar switcher and the global search outside the list' do
    south = create(:organisation, name: 'Suedhang AG')
    member_of(south, ben)
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Hallo', recipients: [ben])
    login_as(ben, scope: :user)
    visit_list
    open_row(conversation)
    expect(page).to have_css("#{lane} [data-lane-title]", text: 'Messestand')
    find_by_id('conversation_reply').set('Ein halber Gedanke')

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

  # The answer to a reply arrives after the lane opened another conversation: it writes
  # nothing there. The composer, the messages and the draft are the second
  # conversation's, and the next reply goes to its people alone.
  it 'keeps the next reply with its visible recipients after a delayed reply' do
    cleo = create(:user, first_name: 'Cleo', last_name: 'Empfaengerin')
    member_of(organisation, cleo)
    first = start_conversation(author: ada, title: 'Erstes Gespraech', body: 'Hallo A', recipients: [ben])
    second = start_conversation(author: cleo, title: 'Zweites Gespraech', body: 'Hallo B', recipients: [ben])
    login_as(ben, scope: :user)
    visit_list
    open_row(first)
    expect(page).to have_css("#{lane} [data-lane-title]", text: first.title)
    hold_answer(organisation_conversation_posts_path(organisation, first), marker: true)
    reply_with('Antwort an Ada')
    wait_for_held_answer
    accept_confirm { open_row(second) }
    expect(page).to have_css("#{lane} [data-lane-title]", text: second.title)
    find_by_id('conversation_reply').set('Entwurf fuer Cleo')
    release_answer(marker: true)

    expect(find('#conversation_composer form')['action']).to end_with(organisation_conversation_posts_path(organisation, second))
    expect(shown_texts).to eq(['Hallo B'])
    expect(find_by_id('conversation_reply').value).to eq('Entwurf fuer Cleo')
    reply_with('Nur fuer Cleo')
    expect(page).to have_css('#conversation_posts [data-conversation-post-body]', text: 'Nur fuer Cleo')
    written = ActsAsTenant.with_tenant(organisation) { ConversationPost.find_by!(plain_text_version: 'Nur fuer Cleo') }
    expect(written.conversation_id).to eq(second.id)
    expect(ActsAsTenant.with_tenant(organisation) { ConversationPost.where(conversation_id: first.id, plain_text_version: 'Nur fuer Cleo').exists? }).to be(false)
  end

  describe 'reopening a conversation' do
    [false, true].each do |refused|
      it "keeps a fresh draft after reopening the same conversation before #{refused ? 'a refused' : 'a successful'} reply arrives" do
        first = start_conversation(author: ada, title: 'Erstes Gespraech', body: 'Hallo A', recipients: [ben])
        second = start_conversation(author: ada, title: 'Zweites Gespraech', body: 'Hallo B', recipients: [ben])
        login_as(ben, scope: :user)
        visit_list
        open_row(first)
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
          open_row(second)
        else
          accept_confirm { open_row(second) }
        end
        expect(page).to have_css("#{lane} [data-lane-title]", text: second.title)
        open_row(first)
        expect(page).to have_css("#{lane} [data-lane-title]", text: first.title)
        expect(find('[data-conversation-view]')['data-conversation-view']).not_to eq(old_token)
        find_by_id('conversation_reply').set('Neuer Entwurf')
        release_answer(marker: true)
        expect(find_by_id('conversation_reply').value).to eq('Neuer Entwurf')
        expect(page).to have_no_css('#conversation-composer-error')
      end
    end
  end

  it 'shows a message written in another browser in the open lane, without a reload' do
    conversation = start_conversation(author: ada, title: 'Messestand', body: 'Wer baut am Montag auf?', recipients: [ben])

    # Both sign in on quiet pages first: the test sign-in belongs to the next request.
    login_as(ben, scope: :user)
    visit_list
    expect(page).to have_css(row(conversation))
    wait_for_streams
    Capybara.using_session(:ada) do
      page.current_window.resize_to(1440, 900)
      login_as(ada, scope: :user)
      visit list_path
      expect(page).to have_css(row(conversation))
      wait_for_streams
    end

    mark_page
    open_row(conversation)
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
    expect(page).to have_current_path(list_path(conversation: conversation.id))
    expect(page_marks).to eq(%w[kept kept])
  end
end
