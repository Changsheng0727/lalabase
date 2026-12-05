# frozen_string_literal: true

require 'rails_helper'

# The conversations above the organisations ("Alle Nachrichten", GET /conversations) in a
# browser, with real clicks: somebody with two organisations in which conversations are on.
#
# What the browser adds to the request spec (who reads what, the doors, the answers:
# spec/requests/all_conversations_spec.rb) and to the read
# (spec/services/conversations/across_organisations_spec.rb):
# * the row in the sidebar above the organisations leads to the page, and one list holds
#   the conversations of both organisations, each row naming its own;
# * a click on a row opens the conversation beside the list, drawn inside its
#   organisation, and the address names it on this page;
# * the page books the read of what it showed, and the answer of that read, which comes
#   from the route of the organisation, draws the row again as a row of this page: with
#   its organisation, still the open one;
# * the "+" opens the form in the lane, "In" is chosen there, and the form, which posts
#   to the route of the organisation chosen, leads the lane back to this page: the new
#   conversation is open and its row is the first of the list without a reload;
# * the select narrows the list to one organisation, the form opened there knows where to
#   write, and a start keeps the narrowing;
# * the translate button of the form asks the AI of the organisation chosen in "In" and
#   no other, also in the moment after "In" changed;
# * answers that arrive late draw nothing they should not: the answer of a read after the
#   reader went on to another list, the rows of a list asked for before a read, and a
#   conversation whose lane was shut while it loaded;
# * the page leaves when its list is gone, and its select says what the list shows.
RSpec.describe 'All messages above the organisations', type: :system do
  let(:north) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:south) { create(:organisation, :conversations_enabled, name: 'Suedhang AG') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Leserin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Schreiber') }

  before do
    Prosopite.pause
    # The switch of the instance is off: each organisation's own switch is on.
    switch_conversations(on: false)
    [north, south].each do |organisation|
      ActsAsTenant.with_tenant(organisation) do
        role = create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE)
        [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
      end
    end
    # The newest message counts as shown after a moment on screen; a short one here.
    stub_const('ConversationsHelper::READ_AFTER_MS', 400)
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def list_path(**) = all_conversations_path(**)
  def row(conversation) = "#conversation_row_#{conversation.id}"
  def lane_title = '#ticket_pane #ticket_display_frame [data-lane-title]'
  def shown_rows = page.all('[data-conversation-row]').map { |each_row| each_row['data-conversation-row'] }

  def start(organisation, author, recipient, title:, body:)
    ActsAsTenant.with_tenant(organisation) do
      result = Actors::StartConversation.call(organisation: organisation, current_user: author,
                                              params: { title: title, body: body, recipient_ids: [recipient.id] })
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  def inbox_row(organisation, user, conversation)
    ActsAsTenant.with_tenant(organisation) do
      Notification.find_by!(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id)
    end
  end

  def shown_texts
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll('#conversation_posts [data-conversation-post-body]'))
           .map((body) => body.innerText.trim())
    JS
  end

  # The address of the page with exactly these parameters, in whatever order the page
  # wrote them.
  def expect_address(**query)
    page.document.synchronize do
      address = URI(page.current_url)
      shown = [address.path, Rack::Utils.parse_nested_query(address.query)]
      shown == [list_path, query.transform_keys(&:to_s)] or raise Capybara::ExpectationNotMet, "the address is #{shown.inspect}"
    end
  end

  def open_row(conversation)
    wait_for_stimulus("#{row(conversation)} a", 'list-row')
    find("#{row(conversation)} a").click
  end

  def live = "[data-controller~='conversation-list-live']"

  # Waits for something no page shows (a row of the database, a request that ended).
  def wait_until(what)
    page.document.synchronize do
      yield or raise Capybara::ExpectationNotMet, "#{what} did not happen"
    end
  end

  # Whether the answer of a request the page sent by itself has arrived, by a part of its address.
  def answered?(part)
    page.evaluate_script(<<~JS)
      performance.getEntriesByType('resource').some((entry) => entry.name.includes(#{part.to_json}) && entry.responseEnd > 0)
    JS
  end

  # The tab is looked at again: the open list asks for its rows.
  def look_at_the_tab = page.execute_script("document.dispatchEvent(new Event('visibilitychange'))")

  it 'lists the conversations of both organisations, opens one beside the list, and its row follows the read' do
    in_north = start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    in_south = start(south, ben, ada, title: 'Lager Sued', body: 'Die Lieferung ist da')
    sign_in ada
    visit select_organisation_path

    # The way there: a row of the sidebar above the organisations.
    find("#sidebar a[href='#{list_path}']", text: I18n.t('navigation.all_conversations')).click

    # One list, the newest post first, and every row says where it is.
    expect(page).to have_css('[data-all-conversations] .layout.hide-content')
    expect(page).to have_current_path(list_path)
    expect(shown_rows).to eq([in_south.id, in_north.id])
    expect(page).to have_css("#{row(in_south)} [data-conversation-organisation]", text: 'Suedhang AG')
    expect(page).to have_css("#{row(in_north)} [data-conversation-organisation]", text: 'Nord GmbH')
    expect(page).to have_css("#{row(in_north)}[data-unread] [data-conversation-dot]")
    expect(page).to have_css("#{row(in_north)} [data-conversation-last]", text: 'Ben Schreiber: Guten Morgen Ada')

    open_row(in_north)

    # The conversation stands beside the list, and the address names it on this page.
    expect(page).to have_css(lane_title, text: 'Budget Nord')
    expect(page).to have_css('[data-all-conversations] .layout.show-content')
    expect(page).to have_current_path(list_path(conversation: in_north.id))
    expect(page).to have_css("#{row(in_north)} a.selected-row")
    expect(shown_texts).to eq(['Guten Morgen Ada'])

    # Once the message stood on screen the read is booked. Its answer comes from the
    # route of the organisation and still draws a row of this page: the organisation is
    # named, the row is the open one, and the other conversation stays unread.
    expect(page).to have_no_css("#{row(in_north)} [data-conversation-unread]", wait: 10)
    expect(page).to have_no_css("#{row(in_north)}[data-unread]")
    expect(page).to have_css("#{row(in_north)} [data-conversation-organisation]", text: 'Nord GmbH')
    expect(page).to have_css("#{row(in_north)} a.selected-row")
    expect(page).to have_css("#{row(in_south)}[data-unread] [data-conversation-dot]")
    expect(inbox_row(north, ada, in_north).state).to eq('read')
    expect(inbox_row(south, ada, in_south).state).to eq('queued')
    expect(page).to have_current_path(list_path(conversation: in_north.id))

    # A reload draws the same: the address is the state of the page.
    visit page.current_url
    expect(page).to have_css(lane_title, text: 'Budget Nord')
    expect(page).to have_css("#{row(in_north)} a.selected-row")
    expect(page).to have_no_css("#{row(in_north)} [data-conversation-unread]")
    expect(shown_rows).to eq([in_south.id, in_north.id])
  end

  it 'starts a conversation from the "+": "In" is chosen in the lane, and the list shows the new one open with its row' do
    earlier = start(north, ben, ada, title: 'Rückfrage', body: 'Kurze Frage')
    sign_in ada
    visit list_path
    expect(page).to have_css(row(earlier))

    wait_for_stimulus('a[data-conversation-new]', 'lane-link')
    find('a[data-conversation-new]').click

    # The form stands in the lane beside the list. Nothing is chosen for the writer:
    # "Senden" waits for "In".
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    expect(page).to have_current_path(list_path(new: 'conversation'))
    expect(find_by_id('conversation_in').value).to eq('')
    expect(page).to have_css('#new_conversation_form button[type="submit"][disabled]')
    expect(page).to have_css(row(earlier))

    find_by_id('conversation_body').set('Von oben geschrieben')
    select 'Suedhang AG', from: 'conversation_in'
    find("#conversation_recipient_#{ben.id}").check
    find_by_id('conversation_title').set('Neues Thema')
    find('#new_conversation_form button[type="submit"]').click

    # Sent: the new conversation is open in the lane of this page, in the organisation
    # that was chosen, and it is the first row of the list without a reload by hand.
    expect(page).to have_css(lane_title, text: 'Neues Thema', wait: 10)
    created = ActsAsTenant.with_tenant(south) { Conversation.find_by!(title: 'Neues Thema') }
    expect(created.organisation_id).to eq(south.id)
    expect(page).to have_current_path(list_path(conversation: created.id))
    expect(page).to have_css("#{row(created)} [data-conversation-organisation]", text: 'Suedhang AG', wait: 10)
    expect(page).to have_css("#{row(created)} a.selected-row")
    expect(page).to have_css("#{row(created)} [data-conversation-last]",
                             text: "#{I18n.t('views.organisations.conversations.shared.you')}: Von oben geschrieben")
    expect(shown_rows).to eq([created.id, earlier.id])
    expect(shown_texts).to eq(['Von oben geschrieben'])
    expect(page).to have_no_css('#new_conversation_form')
  end

  it 'narrows the list to one organisation, writes there from the "+", and keeps the narrowing after the start' do
    in_north = start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    in_south = start(south, ben, ada, title: 'Lager Sued', body: 'Die Lieferung ist da')
    sign_in ada
    visit list_path
    expect(shown_rows).to contain_exactly(in_north.id, in_south.id)

    wait_for_stimulus('form[data-all-conversations-tool="organisation"]', 'auto-submit')
    select 'Suedhang AG', from: 'all-conversations-organisation'

    expect(page).to have_current_path(list_path(org: south.id))
    expect(page).to have_no_css(row(in_north))
    expect(shown_rows).to eq([in_south.id])
    expect(find_by_id('all-conversations-organisation').value).to eq(south.id)

    wait_for_stimulus('a[data-conversation-new]', 'lane-link')
    find('a[data-conversation-new]').click

    # The list says where to write: "In" stands on its organisation, and "Senden" is free.
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    expect_address(org: south.id, new: 'conversation')
    expect(find_by_id('conversation_in').value).to eq(south.id)
    expect(page).to have_css("#conversation_recipient_#{ben.id}")
    find("#conversation_recipient_#{ben.id}").check
    find_by_id('conversation_body').set('Nur im Sueden')
    find('#new_conversation_form button[type="submit"]').click

    expect(page).to have_css(lane_title, wait: 10)
    created = ActsAsTenant.with_tenant(south) { Conversation.order(:created_at).last }
    expect(created.id).not_to eq(in_south.id)
    expect_address(conversation: created.id, org: south.id)
    expect(page).to have_css("#{row(created)} a.selected-row", wait: 10)
    expect(shown_rows).to eq([created.id, in_south.id])
    expect(find_by_id('all-conversations-organisation').value).to eq(south.id)
  end

  # The form leaves the frame of the lane: the answer is the page. While it stayed in the
  # frame (until 2026-12-05), a start from the second page of the list moved the address
  # to the first and left the list on the second, without the new conversation, and the
  # frame, once told to advance the history, pushed its own address with every row opened
  # afterwards: Back then showed the same conversation again.
  it 'shows a conversation started from the second page as the first row of the first, and a row opened afterwards adds nothing to the history' do
    earlier = Array.new(3) { |index| start(north, ben, ada, title: "Thema #{index + 1}", body: 'Kurze Frage') }
    sign_in ada
    visit list_path(page: 2, items: 2)
    expect(shown_rows).to eq([earlier.first.id])

    wait_for_stimulus('a[data-conversation-new]', 'lane-link')
    find('a[data-conversation-new]').click
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    select 'Suedhang AG', from: 'conversation_in'
    find("#conversation_recipient_#{ben.id}").check
    find_by_id('conversation_body').set('Von Seite zwei geschrieben')
    find('#new_conversation_form button[type="submit"]').click

    expect(page).to have_css(lane_title, wait: 10)
    created = ActsAsTenant.with_tenant(south) { Conversation.order(:created_at).last }
    expect_address(conversation: created.id)
    expect(page).to have_css("#{row(created)} a.selected-row")
    expect(shown_rows).to eq([created.id, earlier.last.id])
    expect(shown_texts).to eq(['Von Seite zwei geschrieben'])

    # Another row: the lane shows it, the address names it, and the history has the
    # entries it had (the open conversation is replaced, as after every later choice).
    entries = page.evaluate_script('window.history.length')
    open_row(earlier.last)
    expect(page).to have_css(lane_title, text: 'Thema 3')
    expect_address(conversation: earlier.last.id)
    expect(page).to have_css("#{row(earlier.last)} a.selected-row")
    expect(page.evaluate_script('window.history.length')).to eq(entries)
  end

  # The form is sent to the whole page, and a controller of an organisation cannot draw
  # this one: a refusal comes back as a stream that puts the form into the lane again.
  it 'puts a refused form back into the lane with its text and why, and the page stays as it was' do
    in_north = start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    sign_in ada
    visit list_path(new: 'conversation')
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    select 'Suedhang AG', from: 'conversation_in'
    expect(page).to have_css("#conversation_recipient_#{ben.id}")
    find_by_id('conversation_body').set('Noch ohne Empfaenger')
    expect(page).to have_css('#new_conversation_form button[type="submit"]:not([disabled])')
    find('#new_conversation_form button[type="submit"]').click

    expect(page).to have_css('#ticket_pane #conversation-form-error')
    expect(find_by_id('conversation_body').value).to eq('Noch ohne Empfaenger')
    expect(find_by_id('conversation_in').value).to eq(south.id)
    expect(page).to have_css('[data-all-conversations] .layout.show-content')
    expect_address(new: 'conversation')
    expect(shown_rows).to eq([in_north.id])
    expect(ActsAsTenant.with_tenant(south) { Conversation.count }).to eq(0)

    # The form in the lane is the form again: with a recipient it starts the conversation.
    expect(page).to have_css("#conversation_recipient_#{ben.id}")
    find("#conversation_recipient_#{ben.id}").check
    expect(page).to have_css('#new_conversation_form button[type="submit"]:not([disabled])')
    find('#new_conversation_form button[type="submit"]').click
    expect(page).to have_css(lane_title, wait: 10)
    created = ActsAsTenant.with_tenant(south) { Conversation.order(:created_at).last }
    expect_address(conversation: created.id)
    expect(shown_rows).to eq([created.id, in_north.id])
    expect(shown_texts).to eq(['Noch ohne Empfaenger'])
  end

  # Both lists draw the row of a conversation with one id. The answer of a read sent from
  # the list of an organisation drew its row into the list above them when it arrived
  # after the reader had gone there (until 2026-12-05): with the link of the organisation's
  # list and without the organisation.
  it 'leaves its rows alone when the answer of a read sent from another list arrives' do
    in_north = start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    answer = Queue.new
    allow(Actors::MarkConversationRead).to receive(:call).and_wrap_original do |original, **keywords|
      original.call(**keywords).tap { answer.pop(timeout: 20) }
    end
    sign_in ada
    visit organisation_conversations_path(north, conversation: in_north.id)
    expect(page).to have_css(lane_title, text: 'Budget Nord')

    # The read is booked, and its answer is held back while the reader goes on.
    wait_until('the read') { inbox_row(north, ada, in_north).state == 'read' }
    page.execute_script("window.Turbo.visit(#{list_path.to_json})")
    expect(page).to have_css('[data-all-conversations]')
    expect(page).to have_css("#{row(in_north)} [data-conversation-organisation]", text: 'Nord GmbH')

    # What the row of the late answer finds on this page, noted in the moment it is drawn:
    # the list asks for its rows again after a read, which would put a wrong row right a
    # moment later.
    page.execute_script(<<~JS)
      window.lateRows = []
      document.addEventListener('turbo:before-stream-render', (event) => {
        const targets = event.target.getAttribute('targets') || ''
        if (targets.includes('conversation_row_')) window.lateRows.push(document.querySelectorAll(targets).length)
      })
    JS
    answer.push(:go)
    wait_until('the row of the late answer') { page.evaluate_script('window.lateRows.length') == 1 }
    expect(page.evaluate_script('window.lateRows')).to eq([0])

    expect(page).to have_css("#{row(in_north)} a[href$='#{list_path(conversation: in_north.id)}']")
    expect(page).to have_css("#{row(in_north)} [data-conversation-organisation]", text: 'Nord GmbH')
  ensure
    3.times { answer&.push(:go) }
  end

  # The answer of a read draws its row read. Rows that were asked for before the read was
  # booked still call it unread: arriving after it, they put the unread mark back (until
  # 2026-12-05), and above the organisations no count asked for the rows again.
  it 'does not put the unread mark back with rows that were asked for before the read' do
    in_north = start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    holding = false
    reached = Queue.new
    rows = Queue.new
    allow(Conversations::AcrossOrganisations).to receive(:call).and_wrap_original do |original, **keywords|
      original.call(**keywords).tap do
        if holding
          reached.push(:held)
          rows.pop(timeout: 20)
        end
      end
    end
    sign_in ada
    visit list_path
    expect(page).to have_css("#{row(in_north)}[data-unread]")
    wait_for_stimulus(live, 'conversation-list-live')

    # The list asks, its rows are read (unread), and the answer is held back.
    holding = true
    look_at_the_tab
    expect(reached.pop(timeout: 10)).to eq(:held)
    holding = false

    # Meanwhile the conversation is opened and read: its row is drawn read.
    open_row(in_north)
    expect(page).to have_css(lane_title, text: 'Budget Nord')
    expect(page).to have_no_css("#{row(in_north)}[data-unread]", wait: 10)
    expect(inbox_row(north, ada, in_north).state).to eq('read')

    # The rows of before the read arrive: they are not drawn, and the list asks again.
    # Noted in the moment anything is drawn: the rows asked for again would put a wrong
    # row right a moment later.
    page.execute_script(<<~JS, row(in_north))
      window.unreadAgain = 0
      const unread = arguments[0] + '[data-unread]'
      new MutationObserver(() => { if (document.querySelector(unread)) window.unreadAgain += 1 })
        .observe(document.body, { childList: true, subtree: true, attributes: true })
    JS
    rows.push(:go)
    expect(page).to have_css("#{live}[data-conversation-list-live-asked='2']")
    wait_until('the second answer') { page.evaluate_script("performance.getEntriesByType('resource').filter((entry) => entry.name.includes('live=1') && entry.responseEnd > 0).length") == 2 }
    expect(page).to have_no_css("#{row(in_north)}[data-unread]")
    expect(page).to have_no_css("#{row(in_north)} [data-conversation-unread]")
    expect(page).to have_css("#{row(in_north)} a.selected-row")
    expect(page.evaluate_script('window.unreadAgain')).to eq(0)
  ensure
    3.times { rows&.push(:go) }
  end

  # Escape shuts the lane and takes the conversation out of the address. A conversation
  # that was still on its way then (a deep link) opened the lane again when it arrived
  # (until 2026-12-05), beside an address that named nothing.
  it 'keeps the lane shut when it was shut while its conversation was still on its way' do
    in_north = start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    lane_answer = Queue.new
    allow(Conversations::Locate).to receive(:call).and_wrap_original do |original, **keywords|
      lane_answer.pop(timeout: 20)
      original.call(**keywords)
    end
    sign_in ada
    visit list_path(conversation: in_north.id)
    expect(page).to have_css('[data-all-conversations] .layout.show-content')
    expect(page).to have_css('#ticket_pane[busy]', visible: :all)
    wait_for_stimulus('[data-all-conversations]', 'layout-toggle')

    find('body').send_keys(:escape)
    expect(page).to have_css('[data-all-conversations] .layout.hide-content')
    expect_address

    lane_answer.push(:go)
    expect(page).to have_css('#ticket_pane[complete]', visible: :all)
    expect(page).to have_css('[data-all-conversations] .layout.hide-content')
    expect(page).to have_no_css('[data-all-conversations] .layout.show-content')
    expect_address

    # The row still opens it.
    lane_answer.push(:go)
    open_row(in_north)
    expect(page).to have_css('[data-all-conversations] .layout.show-content')
    expect(page).to have_css(lane_title, text: 'Budget Nord')
    expect_address(conversation: in_north.id)
  ensure
    3.times { lane_answer&.push(:go) }
  end

  # The list is narrowed to an organisation the person then leaves. The page asked for its
  # rows, was answered 404, and kept them (until 2026-12-05): titles and last lines of
  # conversations the person may no longer read. The page leaves instead.
  it 'leaves the page when its list is gone, and keeps no row of it' do
    # A third organisation: with one left, the page would lead on to the list of that one
    # (a redirect, which made the page leave before as well).
    east = create(:organisation, :conversations_enabled, name: 'Ostwerk KG')
    ActsAsTenant.with_tenant(east) do
      create(:membership, user: ada, organisation: east, active: true,
                          role: create(:role, organisation: east, title: Role::ACCOUNT_ADMIN_TITLE))
    end
    start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    in_south = start(south, ben, ada, title: 'Lager Sued', body: 'Die Lieferung ist da')
    sign_in ada
    visit list_path(org: south.id)
    expect(page).to have_css(row(in_south), text: 'Lager Sued')
    wait_for_stimulus(live, 'conversation-list-live')

    Membership.find_by!(user: ada, organisation: south).update!(active: false)
    look_at_the_tab

    expect(page).to have_no_css('[data-conversation-row]')
    expect(page).to have_no_text('Lager Sued')
    expect(page).to have_no_text('Die Lieferung ist da')
    expect(page).to have_no_css('[data-all-conversations]')
  end

  # A draft stands in the lane, and the select is set to another organisation: the page
  # asks before the draft is lost. After "no" the select kept showing the organisation
  # that was not taken (until 2026-12-05), above rows and a draft of the other.
  it 'puts the select back to what the list shows when the question about a draft is answered with no' do
    in_north = start(north, ben, ada, title: 'Budget Nord', body: 'Guten Morgen Ada')
    in_south = start(south, ben, ada, title: 'Lager Sued', body: 'Die Lieferung ist da')
    sign_in ada
    visit list_path(new: 'conversation')
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    find_by_id('conversation_body').set('Noch nicht gesendet')
    wait_for_stimulus('form[data-all-conversations-tool="organisation"]', 'auto-submit')
    wait_for_stimulus('[data-all-conversations]', 'lane-draft-guard')

    dismiss_confirm { select 'Suedhang AG', from: 'all-conversations-organisation' }

    expect(find_by_id('all-conversations-organisation').value).to eq('')
    expect_address(new: 'conversation')
    expect(shown_rows).to contain_exactly(in_north.id, in_south.id)
    expect(find_by_id('conversation_body').value).to eq('Noch nicht gesendet')

    # "Yes" narrows the list, as before.
    accept_confirm { select 'Suedhang AG', from: 'all-conversations-organisation' }
    expect(page).to have_current_path(list_path(org: south.id))
    expect(shown_rows).to eq([in_south.id])
    expect(find_by_id('all-conversations-organisation').value).to eq(south.id)
  end

  # "In" changes from one organisation to another, and the part of the form that belongs
  # to the new one (its people, whose AI translates) arrives a moment later. Until
  # 2026-12-05 the translate button kept asking the organisation chosen before for that
  # moment: a draft written for one organisation went to the provider of the other.
  describe 'the translate button of the form' do
    # The door of every organisation that was asked to translate, in order.
    let(:asked) { [] }
    # Holds the part of the form that belongs to the south until the example lets it go.
    let(:south_part) { Queue.new }
    let(:provider) { instance_double(Lalabase::Llm::OpenAiProvider, billing_credential: nil, provider_name: 'openai') }

    before do
      [north, south].each { |organisation| organisation.update!(ai_enabled: true) }
      allow_any_instance_of(Organisation).to receive(:has_valid_ai_configuration?).and_return(true)
      allow(Lalabase::Llm::UsageTracking).to receive(:record)
      allow(Lalabase::Llm::Factory).to receive(:chat_recipient_label) { |organisation, **| "KI von #{organisation.name}" }
      allow(Lalabase::Llm::Factory).to receive(:for_feature).with(:draft_translation, anything).and_return(provider)
      allow(provider).to receive(:chat) do |messages:, **|
        { content: "[uebersetzt] #{messages.last.fetch(:content)}", stop_reason: 'stop', model_used: 'small-model', token_usage: {} }
      end
      allow(Translations::Draft).to receive(:call).and_wrap_original do |original, **keywords|
        asked << keywords.fetch(:organisation).name
        original.call(**keywords)
      end
      allow(Conversations::Recipients).to receive(:for).and_wrap_original do |original, **keywords|
        south_part.pop(timeout: 20) if keywords.fetch(:organisation).id == south.id
        original.call(**keywords)
      end
    end

    # Never leave a request of the server waiting behind an example that failed.
    after { 3.times { south_part.push(:go) } }

    def translate_button = find('#new_conversation_form [data-neo-translate-target="button"]', visible: :all)
    def translate_line = find('#new_conversation_form [data-neo-translate-target="line"]')
    def goes_to(organisation) = I18n.t('components.translate.recipient', provider: "KI von #{organisation.name}", raise: true)

    it 'asks the AI of the organisation chosen, and nobody while that organisation is on its way' do
      sign_in ada
      visit list_path(new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')
      wait_for_stimulus('#new_conversation_form', 'neo-translate')

      select 'Nord GmbH', from: 'conversation_in'
      expect(translate_line).to have_text(goes_to(north))
      expect(translate_button).not_to be_disabled
      find_by_id('conversation_body').set('Nur fuer den Sueden bestimmt')

      # The south is chosen, and its part of the form is held back: the frame still shows
      # the people and the AI of the north.
      select 'Suedhang AG', from: 'conversation_in'
      expect(page).to have_css('#new_conversation_form button[type="submit"][disabled]')
      expect(page).to have_css("#conversation_recipients [data-neo-translate-target='source'][data-organisation='#{north.id}']",
                               visible: :all)

      # Nobody is named, and nothing can be sent: not with the button, and not by
      # choosing a language, which translates at once.
      expect(translate_line).to have_no_text(goes_to(north))
      expect(translate_button).to be_disabled
      find('#new_conversation_form [data-neo-translate-target="trigger"]').click
      find('#new_conversation_form [role="menuitemradio"]', text: I18n.t('components.translate.languages.fr', raise: true)).click
      expect(page).to have_css('#new_conversation_form [data-neo-translate-target="language"]', text: 'FR')
      expect(find_by_id('conversation_body').value).to eq('Nur fuer den Sueden bestimmt')
      expect(asked).to eq([])

      # Its part arrives: the line names the AI of the south, and the button asks it.
      south_part.push(:go)
      expect(translate_line).to have_text(goes_to(south))
      expect(translate_button).not_to be_disabled
      translate_button.click

      expect(page).to have_field('conversation_body', with: '[uebersetzt] Nur fuer den Sueden bestimmt')
      expect(asked).to eq(['Suedhang AG'])
    end
  end
end
