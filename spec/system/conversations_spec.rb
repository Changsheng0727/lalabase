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
# * the read of a message that arrived by itself is sent as the page's own
#   request, and the read of what the reader asked for as theirs;
# * a page that is open when the participation ends, or when the membership is
#   deactivated, can send nothing more and leaves.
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
      # Ben finds the row in his inbox; it names the conversation and its last message.
      visit organisation_notifications_path(organisation, state_filters: %w[read unread])
      row = find("[data-notification-id='#{row_of(ben).id}']")
      expect(row).to have_text('Budget Nord')
      expect(row).to have_text('Ada Autorin: Guten Morgen Ben')

      # The row leads to the conversation (its full view; on this wide window a click
      # opens it in the lane, spec/system/inbox_conversations_spec.rb). Arriving there
      # has read nothing yet; the page says what it showed once the message stood on screen.
      visit row.find('a.inbox-row__link')['data-inbox-master-item-fullview-url-value']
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

    # The reads this page has sent, each as what it said about itself: '1' for
    # the read of a post that arrived by itself, nil for the reader's own.
    def reads_sent
      page.evaluate_script(<<~JS)
        performance.getEntriesByType('resource').map((entry) => new URL(entry.name))
                   .filter((address) => address.pathname.endsWith('/read'))
                   .map((address) => address.searchParams.get('live'))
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
      # Nobody asked for that message, so the page says the read is its own:
      # it keeps no session alive (spec/requests/conversation_live_throttle_spec.rb).
      expect_said_shown(arrived)
      expect(page).to have_no_css('#conversation_live_notice a')
      expect(reads_sent.last).to eq('1')
      expect(read_mark_in(started, ben)).to eq(arrived.position)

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
      # The line is a pill in the middle of a strip as wide as the column. Only
      # the pill takes a click: what stands under the strip beside it can still
      # be clicked and selected.
      beside, on_pill = page.evaluate_script(<<~JS)
        (() => {
          const strip = document.getElementById('conversation_live_notice')
          const link = strip.querySelector('a')
          const band = strip.getBoundingClientRect()
          const pill = link.getBoundingClientRect()
          const middle = pill.top + pill.height / 2
          const hit = document.elementFromPoint(band.left + 4, middle)
          return [band.left + 4 < pill.left && hit !== null && !strip.contains(hit),
                  document.elementFromPoint(pill.left + pill.width / 2, middle) === link]
        })()
      JS
      expect(beside).to be(true)
      expect(on_pill).to be(true)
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
      # And the read of it is theirs: they asked, so they are there.
      expect_said_shown(newest)
      expect(reads_sent.last).to be_nil

      # The reply continues from there.
      reply_with('Danke euch')
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 4)
      expect(shown_texts.last).to eq('Danke euch')
      expect(read_mark_in(started, ben)).to be >= newest.position
    end

    # The session ended while the page was open (a sign-out on another host).
    # The channel passes no signal on to it any more (it asks the session and
    # the read rule for every signal), so the page learns nothing of the post.
    # When it asks by itself (the tab is looked at again), it asks once, as a
    # script, is answered 401 instead of being sent to the sign-in page, draws
    # nothing and does not ask again.
    it 'hears no signal once the session has ended, and asks once and stays quiet when looked at again' do
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      wait_for_live_loads(1)
      stamp = find_by_id(Conversations::LiveSignal::SIGNAL_ID, visible: :all)['data-stamp']

      ben.increment!(:session_version)
      post_by(ada, 'Nach dem Abmelden')

      # A signal that reached the page would have been drawn and asked about by now.
      sleep 1.5
      expect(find_by_id(Conversations::LiveSignal::SIGNAL_ID, visible: :all)['data-stamp']).to eq(stamp)
      expect(live_loads.size).to eq(1)

      page.execute_script('document.dispatchEvent(new Event("visibilitychange"))')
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
    # A tap leads to the first new message, below the head that is pinned to
    # the top of the window, and leaves the address alone: as a plain link the
    # message landed under that head, and Back only scrolled.
    it 'shows the line above the bottom bar on a phone, and a tap leads to the first new message below the fixed head' do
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

      # More than a window of messages behind the first, so a jump can put it
      # anywhere, the very top of the window included.
      3.times { |index| post_by(cleo, "Noch eine #{index + 1}: #{'ein langer Satz ' * 60}") }
      expect(page).to have_css('#conversation_live_notice a', text: I18n.t('views.organisations.conversations.show.arrived', count: 4))
      address_before, entries_before = page.evaluate_script('[location.href, history.length]')

      find('#conversation_live_notice a').click

      top, head_bottom = page.document.synchronize(5) do
        top, head_bottom = page.evaluate_script(<<~JS)
          [document.getElementById('conversation_post_#{first.id}').getBoundingClientRect().top,
           document.querySelector('.mobile-page-head').getBoundingClientRect().bottom]
        JS
        top < 400 or raise Capybara::ExpectationNotMet, "the first new message stands at #{top}"
        [top, head_bottom]
      end
      expect(head_bottom).to be > 40
      expect(top).to be >= head_bottom
      expect(top).to be < head_bottom + 40
      # No entry in the history, no hash: Back still leaves the conversation.
      expect(page.evaluate_script('[location.href, history.length]')).to eq([address_before, entries_before])
    ensure
      page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
    end

    # The tab is looked at again (visibilitychange): the page asks once,
    # whatever the stamps say (conversation-live#lookedAt). Somebody who no
    # longer reads the conversation hears no signal (Conversations::LiveChannel
    # stops the stream), so this is how such a page asks next.
    def look_at_the_tab_again
      page.execute_script('document.dispatchEvent(new Event("visibilitychange"))')
    end

    # The membership is deactivated while the page listens. The channel passes
    # no signal on to them any more; the page's next question (here: the tab is
    # looked at again) is answered with the way to the organisation picker (in
    # front of every controller of an organisation), which is no 404: until
    # 2026-11-30 the page took a redirect for "no answer" and stayed, with its
    # messages, its reply field and its stream.
    # Until 2026-12-03 the example waited for the page to leave by itself. It
    # did only when the question the page asks once its stream connects came in
    # after the deactivation, and a slow runner turned it red.
    it 'leaves the page of a member who was deactivated, and never shows them the next message' do
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
      expect(shown_texts).to eq(['Guten Morgen'])

      Membership.where(user_id: ben.id, organisation_id: organisation.id).update_all(active: false)
      post_by(ada, 'Nur noch fuer Cleo')
      look_at_the_tab_again

      expect(page).to have_no_css('#conversation_posts', wait: 10)
      expect(page).to have_current_path(select_organisation_path)
      expect(page).to have_no_css('#conversation_reply')
      expect(page).to have_no_text('Guten Morgen')
      expect(page).to have_no_text('Nur noch fuer Cleo')
    end

    # The participation ends while the page listens. The channel passes no
    # signal on to them any more; the page's next question (the tab is looked
    # at again) is answered with the 404 of a conversation that is not there,
    # and the page leaves. The message is never drawn. (The same race as above
    # until 2026-12-03.)
    it 'leaves the page of somebody whose participation ended, and never shows them the next message' do
      sign_in ben
      visit organisation_conversation_path(organisation, started)
      expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
      expect(shown_texts).to eq(['Guten Morgen'])

      ConversationParticipant.where(conversation_id: started.id, user_id: ben.id).delete_all
      post_by(ada, 'Nur noch fuer Cleo')
      look_at_the_tab_again

      expect(page).to have_no_css('#conversation_reply', wait: 10)
      expect(page).to have_no_css('#conversation_posts')
      expect(page).to have_no_text('Nur noch fuer Cleo')
    end
  end
end
