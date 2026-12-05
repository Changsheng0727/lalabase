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
#   write, and a start keeps the narrowing.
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
end
