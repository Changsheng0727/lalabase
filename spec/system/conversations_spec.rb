# frozen_string_literal: true

require 'rails_helper'

# With two browsers and real clicks: one person starts a conversation, the
# other finds it in their inbox, opens it and answers; both write and each
# page follows the other; and then one of them loses the access while their
# page is still open.
#
# What the browser adds to the request specs:
# * the read is booked by the page and only once the newest message stood on
#   screen (the conversation-read controller), not by opening the page;
# * Enter sends a reply, and the other's open page shows it without a click
#   (the live signal carries a stamp; the page asks for the message);
# * a page that is open when the participation ends can send nothing more.
RSpec.describe 'A conversation between two people', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }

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

  def conversation = Conversation.order(:created_at).last
  def posts = ConversationPost.where(conversation_id: conversation.id).in_order.to_a
  def row_of(user) = Notification.find_by!(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id)
  def read_mark(user) = conversation.read_position_of(user)

  # Read in one step inside the browser: a post that arrives twice (with the
  # reader's own answer and with the live signal) is replaced in place, and a
  # read element by element could meet one that just left the page.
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

  # The page has told the server that it showed this post.
  def expect_said_shown(post)
    expect(page).to have_css("[data-controller~='conversation-read'][data-conversation-read-read-value='#{post.id}']", wait: 10)
  end

  it 'is started, received, opened, answered, written in at once, and closed for somebody who leaves' do
    # Both sign in on quiet pages first: the test sign-in belongs to the next request.
    sign_in ada
    visit organisation_conversations_path(organisation)
    expect(page).to have_text(I18n.t('views.organisations.conversations.index.empty_title'))
    Capybara.using_session(:ben) do
      page.driver.browser.manage.window.resize_to(1400, 900)
      sign_in ben
      visit organisation_notifications_path(organisation, state_filters: %w[read unread])
      expect(page).to have_css('#flash, body')
    end

    # Ada starts a conversation with Ben.
    find("a[title='#{I18n.t('views.organisations.conversations.shared.new_message')}']", match: :first).click
    check 'Ben Leser'
    fill_in I18n.t('views.organisations.conversations.new.body'), with: 'Guten Morgen Ben'
    fill_in I18n.t('views.organisations.conversations.new.conversation_title'), with: 'Budget Nord'
    click_button I18n.t('views.organisations.conversations.new.submit')

    expect(page).to have_css('[data-conversation-name]', text: 'Budget Nord')
    expect(shown_texts).to eq(['Guten Morgen Ben'])
    expect(row_of(ben)).to have_attributes(state: 'queued', group_count: 1)

    Capybara.using_session(:ben) do
      # Ben finds the row in his inbox; it names the event, not the title.
      visit organisation_notifications_path(organisation, state_filters: %w[read unread])
      row = find("[data-notification-id='#{row_of(ben).id}']")
      expect(row).to have_text(I18n.t('views.organisations.notifications.event_short.conversation_posted'))
      expect(row).to have_no_text('Budget Nord')

      # The row leads to the conversation. Arriving there has read nothing yet;
      # the page says what it showed once the message stood on screen.
      row.find('a', match: :first).click
      expect(page).to have_current_path(organisation_conversation_path(organisation, conversation), ignore_query: true)
      expect(shown_texts).to eq(['Guten Morgen Ben'])
      expect(page).to have_css('[data-conversation-new-divider]')
      expect_said_shown(posts.first)
      expect(row_of(ben).state).to eq('read')
      expect(read_mark(ben)).to eq(1)

      # Enter sends the reply; the field is empty again.
      reply_with('Hallo Ada')
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
      expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada'])
      expect(find_by_id('conversation_reply').value).to eq('')
    end

    # Ada's page is still open: Ben's reply arrives there without a click (the
    # live signal; the page asked for the message itself).
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
    expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada'])

    # Both write, one after the other, each from a page that follows the
    # conversation: every page ends with the same messages in the same order.
    # (A reply from a page that has NOT shown the other's message is the request
    # spec's: "brings along what somebody else wrote since the page was drawn".)
    reply_with('Ada schreibt')
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 3)
    Capybara.using_session(:ben) do
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 3)
      reply_with('Ben schreibt')
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 4)
      expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada', 'Ada schreibt', 'Ben schreibt'])
    end
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 4)
    expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada', 'Ada schreibt', 'Ben schreibt'])
    expect(posts.map(&:position)).to eq([1, 2, 3, 4])

    # Ben's participation ends while his page is open. The page can send
    # nothing more, and the list shows him nothing.
    ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all
    Capybara.using_session(:ben) do
      reply_with('Noch schnell')
      expect(page).to have_no_css('#conversation_reply', wait: 10)
      expect(posts.map(&:plain_text_version)).to eq(['Guten Morgen Ben', 'Hallo Ada', 'Ada schreibt', 'Ben schreibt'])

      visit organisation_conversations_path(organisation)
      expect(page).to have_text(I18n.t('views.organisations.conversations.index.empty_title'))
      expect(page).to have_no_text('Budget Nord')
    end

    # Ada is alone in the conversation now, and a conversation nobody else reads
    # takes no message: the reply is refused, the reason stands beside the field
    # and the text is still in it.
    reply_with('Ada schreibt weiter')
    expect(page).to have_css('#conversation-composer-error', text: I18n.t('services.actors.conversations.alone'))
    expect(find_by_id('conversation_reply').value).to eq('Ada schreibt weiter')
    expect(posts.size).to eq(4)
  end

  # The list is reached and a conversation opened with the keyboard alone.
  it 'opens a conversation from the list with the keyboard' do
    result = Actors::StartConversation.call(organisation: organisation, current_user: ben,
                                            params: { title: 'Rückfrage', body: 'Kurze Frage', recipient_ids: [ada.id] })
    expect(result).to be_success
    sign_in ada
    visit organisation_conversations_path(organisation)

    link = find("[data-conversation-row='#{result.resource.id}'] a")
    expect(link['aria-label']).to include('Rückfrage').and include(I18n.t('views.organisations.conversations.index.unread_label', count: 1))
    link.send_keys(:enter)

    expect(page).to have_css('[data-conversation-name]', text: 'Rückfrage')
    expect(page).to have_field(I18n.t('views.organisations.conversations.composer.label'))
  end

  # The live signal: a message of somebody else appears in an open
  # conversation without a click, and what the reader was typing stays as it
  # was, with the caret where it stood. The stream carried a stamp; the page
  # asked for the message itself.
  describe 'while a conversation is open' do
    let(:cleo) { create(:user, first_name: 'Cleo', last_name: 'Dritt') }
    let!(:started) do
      create(:membership, user: cleo, organisation: organisation, role: role, active: true)
      Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                     params: { title: 'Budget Nord', body: 'Guten Morgen', recipient_ids: [ben.id, cleo.id] }).resource
    end

    def post_by(author, body)
      result = Actors::PostToConversation.call(conversation: Conversation.find(started.id), params: { body: body },
                                               current_user: author)
      result.success? ? result.resource : raise(result.errors.to_s)
    end

    def read_mark_in(conversation, user) = Conversation.find(conversation.id).read_position_of(user)

    def draft_state
      page.evaluate_script(<<~JS)
        (() => {
          const field = document.getElementById('conversation_reply')
          return [field.value, document.activeElement === field, field.selectionStart, field.selectionEnd]
        })()
      JS
    end

    # The live loads this page has finished, with the status of each answer.
    def live_loads
      page.evaluate_script(<<~JS)
        performance.getEntriesByType('resource').filter((entry) => entry.name.includes('live=1'))
                   .map((entry) => entry.responseStatus)
      JS
    end

    # A page asks once by itself when its stream connects. An example that
    # needs the page NOT to know of a post waits for that answer first.
    def wait_for_live_loads(count)
      page.document.synchronize(10) do
        live_loads.size >= count or raise Capybara::ExpectationNotMet, "#{live_loads.size} live loads, expected #{count}"
      end
    end

    it 'shows a new message without a click and keeps the draft and the caret' do
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      expect(shown_texts).to eq(['Guten Morgen'])
      expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)

      field = find_by_id('conversation_reply')
      field.send_keys('Ich schreibe gerade')
      page.execute_script("document.getElementById('conversation_reply').setSelectionRange(4, 4)")
      expect(draft_state).to eq(['Ich schreibe gerade', true, 4, 4])

      arrived = post_by(ada, 'Noch etwas von Ada')

      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
      expect(shown_texts).to eq(['Guten Morgen', 'Noch etwas von Ada'])
      expect(page).to have_css('#conversation_live_notice a', text: I18n.t('views.organisations.conversations.show.arrived', count: 1))
      expect(draft_state).to eq(['Ich schreibe gerade', true, 4, 4])

      # The message stands on screen: the read is booked, and the line goes.
      expect_said_shown(arrived)
      expect(page).to have_no_css('#conversation_live_notice a')

      # The reply goes out with what the page shows now.
      field.send_keys([:end], ' und sende', :enter)
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 3)
      expect(shown_texts.last).to eq('Ich schreibe gerade und sende')
    end

    # The reader has scrolled up to older messages. Two messages arrive, a few
    # moments apart (two signals, two answers): the line counts both and leads
    # to the first, nothing is read while they stand below the fold, and the
    # line goes once the reader is down and the read is booked.
    it 'counts what arrives while the reader looks further up, and reads it only when it is seen' do
      Array.new(14) { |index| post_by(cleo, "Ältere Nachricht #{index + 1}: #{'ein langer Satz ' * 40}") }
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
      page.scroll_to(find('[data-conversation-name]'), align: :top)

      first = post_by(ada, 'Erste neue Nachricht')
      expect(page).to have_css('#conversation_live_notice a', text: I18n.t('views.organisations.conversations.show.arrived', count: 1))
      second = post_by(ada, 'Zweite neue Nachricht')
      expect(page).to have_css('#conversation_live_notice a', text: I18n.t('views.organisations.conversations.show.arrived', count: 2))
      expect(find('#conversation_live_notice a')[:href]).to end_with("#conversation_post_#{first.id}")
      expect(shown_texts.last(2)).to eq(['Erste neue Nachricht', 'Zweite neue Nachricht'])
      # Below the fold, so the read controller has nothing to book.
      expect(page.evaluate_script(<<~JS)).to be(true)
        document.getElementById('conversation_post_#{second.id}').getBoundingClientRect().top > window.innerHeight
      JS
      expect(read_mark_in(started, ben)).to be < first.position

      page.scroll_to(find_by_id('conversation_reply'))
      expect_said_shown(second)
      expect(page).to have_no_css('#conversation_live_notice a')
      expect(read_mark_in(started, ben)).to eq(second.position)
    end

    # A click on "Neue Nachrichten laden" is the reader's own. Turbo renders its
    # answer; the conversation-live controller takes the append and puts the
    # posts in by position, and the reply field names the newest of them as
    # shown. The stream is silent here, so the click is what brings them.
    it 'loads what came since on a click, in the order of the conversation, and names it as shown' do
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      wait_for_live_loads(1)
      allow(Conversations::LiveSignal).to receive(:call)
      post_by(cleo, 'Zweite Nachricht')
      newest = post_by(ada, 'Dritte Nachricht')
      expect(shown_texts).to eq(['Guten Morgen'])

      click_link I18n.t('views.organisations.conversations.show.newer')

      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 3)
      expect(shown_texts).to eq(['Guten Morgen', 'Zweite Nachricht', 'Dritte Nachricht'])
      expect(find('#conversation_composer input[name="seen_up_to"]', visible: :all).value).to eq(newest.id)
      expect(find_by_id('conversation_after', visible: :all).value).to eq(newest.position.to_s)
      # What the reader asked for is no news to them: the line stays empty.
      expect(page).to have_no_css('#conversation_live_notice a')
      expect(live_loads.size).to eq(1)

      # The reply continues from there.
      reply_with('Danke euch')
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 4)
      expect(shown_texts.last).to eq('Danke euch')
      expect(read_mark_in(started, ben)).to be >= newest.position
    end

    # The session ended while the page was open (a sign-out on another host).
    # The signal still arrives. The page asks once, as a script, is answered
    # 401 instead of being sent to the sign-in page, draws nothing and does
    # not ask again.
    it 'asks once and stays quiet when the session has ended' do
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      wait_for_live_loads(1)

      ben.increment!(:session_version)
      post_by(ada, 'Nach dem Abmelden')

      wait_for_live_loads(2)
      expect(live_loads.last).to eq(401)
      # Two pauses of a retry would have passed by now (1 s, then 2 s).
      sleep 3.5
      expect(live_loads.size).to eq(2)
      expect(shown_texts).to eq(['Guten Morgen'])
    end

    # On a phone the bottom bar of the shell is pinned to the foot of the
    # window, above everything else. The line stands above it: behind it,
    # nobody saw it and nobody could tap it, in exactly the case it is for.
    it 'shows the line above the bottom bar on a phone, where it can be tapped' do
      Array.new(14) { |index| post_by(cleo, "Ältere Nachricht #{index + 1}: #{'ein langer Satz ' * 40}") }
      sign_in ben
      page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844, deviceScaleFactor: 1, mobile: true)
      visit organisation_conversation_path(organisation, started, viewport: 'mobile')
      expect(page).to have_css('.mobile-bottom-bar')
      wait_for_live_loads(1)
      page.scroll_to(find('[data-conversation-name]'), align: :top)

      first = post_by(ada, 'Erste neue Nachricht')
      expect(page).to have_css('#conversation_live_notice a', text: I18n.t('views.organisations.conversations.show.arrived', count: 1))

      line, bar, on_top = page.evaluate_script(<<~JS)
        (() => {
          const link = document.querySelector('#conversation_live_notice a')
          const box = link.getBoundingClientRect()
          const bar = document.querySelector('.mobile-bottom-bar').getBoundingClientRect()
          const hit = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2)
          return [box.bottom, bar.top, hit === link]
        })()
      JS
      expect(line).to be <= bar
      expect(on_top).to be(true)

      # A tap leads to the first of them.
      find('#conversation_live_notice a').click
      expect(page.evaluate_script(<<~JS)).to be(true)
        (() => {
          const box = document.getElementById('conversation_post_#{first.id}').getBoundingClientRect()
          return box.top >= 0 && box.top < window.innerHeight
        })()
      JS
    ensure
      page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
    end

    # The participation ends while the page listens. The signal still arrives
    # (it says nothing), the page asks for the message, the answer is the 404 of
    # a conversation that is not there, and the page leaves. The message is
    # never drawn.
    it 'leaves the page of somebody whose participation ended, and never shows them the next message' do
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
      expect(shown_texts).to eq(['Guten Morgen'])

      ConversationParticipant.where(conversation_id: started.id, user_id: ben.id).delete_all
      post_by(ada, 'Nur noch fuer Cleo')

      expect(page).to have_no_css('#conversation_reply', wait: 10)
      expect(page).to have_no_css('#conversation_posts')
      expect(page).to have_no_text('Nur noch fuer Cleo')
    end
  end
end
