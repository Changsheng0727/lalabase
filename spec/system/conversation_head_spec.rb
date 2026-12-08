# frozen_string_literal: true

require 'rails_helper'

# What:  the head of an open conversation, with real clicks: the "···" (a title,
#        mute, archive) and "+ Person" (adding somebody, removing somebody), in
#        the lane beside the list, on a phone, and in the list above the
#        organisations.
# Why:   the request specs pin who may do what. This pins that the page carries
#        it: a menu item opens its form and "Abbrechen" closes it, the answers
#        are drawn into the opening that asked, the row beside the lane follows a
#        change without a reload (an archived conversation leaves "Alle"), and a
#        person is removed only after a question.
# How:   Ada, an account admin, started a conversation with Ben and Gus; the
#        state is read from the database after each step.
RSpec.describe 'The head of a conversation', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:gus) { create(:user, first_name: 'Gus', last_name: 'Kunde') }
  let(:dora) { create(:user, first_name: 'Dora', last_name: 'Neu') }

  let(:conversation) { start(organisation) }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [ada, ben, gus, dora].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def start(in_organisation)
    ActsAsTenant.with_tenant(in_organisation) do
      result = Actors::StartConversation.call(organisation: in_organisation, current_user: ada,
                                              params: { body: 'Das Angebot steht.', recipient_ids: [ben.id, gus.id] })
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  def people_of(of_conversation) = ConversationParticipant.where(conversation_id: of_conversation.id).pluck(:user_id)
  def row(of_conversation) = "#conversation_row_#{of_conversation.id}"
  def head_key(key) = I18n.t("views.organisations.conversations.head.#{key}")
  def panel_key(key, **) = I18n.t("views.organisations.conversation_participants.panel.#{key}", **)

  def open_menu
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')
    find('[data-conversation-menu] summary').click
  end

  def choose_in_menu(key)
    open_menu
    within('[data-conversation-menu] .more-menu__items') { click_on head_key(key) }
  end

  it 'gives a title, mutes and archives from the "···" beside the list, and the row follows' do
    sign_in ada
    visit organisation_conversations_path(organisation, conversation: conversation.id)
    expect(page).to have_css(row(conversation), text: 'Ben Leser')

    # A menu item opens its form, "Abbrechen" closes it again.
    choose_in_menu('give_title')
    field = find_field(head_key('title_field'))
    expect(field).to match_selector(':focus')
    click_on head_key('cancel')
    expect(page).to have_no_field(head_key('title_field'))

    choose_in_menu('give_title')
    fill_in head_key('title_field'), with: 'Budget Nord'
    within('[data-conversation-head-form="title"]') { click_on head_key('save') }

    expect(page).to have_css('#conversation_title', exact_text: 'Budget Nord')
    expect(page).to have_no_field(head_key('title_field'))
    expect(page).to have_css(row(conversation), text: 'Budget Nord')
    expect(conversation.reload.title).to eq('Budget Nord')

    choose_in_menu('mute')
    expect(page).to have_css('[data-conversation-muted]', text: head_key('muted'))
    expect(conversation.muted_by?(ada)).to be(true)

    choose_in_menu('archive')
    expect(page).to have_css('[data-conversation-archived]', text: head_key('archived'))
    expect(page).to have_no_css(row(conversation))
    expect(conversation.archived_by?(ada)).to be(true)

    click_on I18n.t('views.organisations.conversations.index.tabs.archived')
    expect(page).to have_css(row(conversation), text: 'Budget Nord')

    # Out of the archive again, from the menu of the lane that row opens.
    find("#{row(conversation)} a").click
    choose_in_menu('unarchive')
    expect(page).to have_no_css('[data-conversation-archived]')
    expect(page).to have_no_css(row(conversation))
    expect(conversation.archived_by?(ada)).to be(false)
  end

  # A message takes the conversation out of the archive of everybody who did
  # not mute it. The page that said "Archiviert" learns it with the message
  # (the live load), and only the person's own marks and the two items of the
  # "···" are drawn again: a menu that stands open stays open.
  it 'drops "Archiviert" from an open head when a message of somebody else takes it out of the archive' do
    sign_in ben
    visit organisation_conversations_path(organisation, conversation: conversation.id)
    choose_in_menu('archive')
    expect(page).to have_css('[data-conversation-archived]')

    open_menu
    expect(page).to have_css('[data-conversation-menu][open]', text: head_key('unarchive'))
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                             params: { body: 'Noch eine Frage.' }, current_user: ada)
    raise result.errors.to_s unless result.success?

    expect(page).to have_css('[data-conversation-post-body]', text: 'Noch eine Frage.')
    expect(page).to have_no_css('[data-conversation-archived]')
    expect(page).to have_css('[data-conversation-menu][open]', text: head_key('archive'))
    expect(page).to have_no_css('[data-conversation-menu]', text: head_key('unarchive'))
    expect(conversation.archived_by?(ben)).to be(false)
  end

  it 'adds a person after saying what they will read, and removes one only after a question' do
    sign_in ben
    visit organisation_conversations_path(organisation, conversation: conversation.id)
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')

    find('[data-conversation-add-person]').click
    within('[data-conversation-people-panel]') do
      expect(page).to have_css('[data-participant-name]', count: 3)
      expect(page).to have_css('[data-conversation-history-warning]', text: panel_key('history_warning'))
      # Neither the creator nor oneself can be removed.
      expect(page).to have_css('[data-participant-remove]', count: 1)
      select 'Dora Neu', from: panel_key('add_label')
      click_on panel_key('add')
    end

    expect(page).to have_css('[data-conversation-people]', text: 'Dora Neu')
    expect(page).to have_css('[data-conversation-people-panel] [data-participant-name]', text: 'Dora Neu')
    expect(people_of(conversation)).to include(dora.id)

    # A "no" keeps the person.
    remove_gus = "[data-conversation-participant='#{gus.id}'] [data-participant-remove]"
    dismiss_confirm(panel_key('confirm_remove', name: 'Gus Kunde')) { find(remove_gus).click }
    expect(people_of(conversation)).to include(gus.id)

    accept_confirm(panel_key('confirm_remove', name: 'Gus Kunde')) { find(remove_gus).click }
    expect(page).to have_no_css("[data-conversation-participant='#{gus.id}']")
    expect(page).to have_no_css('[data-conversation-people]', text: 'Gus Kunde')
    expect(people_of(conversation)).not_to include(gus.id)

    within('[data-conversation-people-panel]') { click_on panel_key('close') }
    expect(page).to have_no_css('[data-conversation-people-panel]')
  end

  # The address of "+ Person" opened in a tab of its own: the panel's page, with
  # a script. Turbo sends its forms and draws the answer into this page.
  it 'adds and removes on the page of the panel, and "Schließen" leads back to the conversation' do
    sign_in ada
    visit new_organisation_conversation_participant_path(organisation, conversation)
    within('[data-conversation-people-panel]') do
      select 'Dora Neu', from: panel_key('add_label')
      click_on panel_key('add')
    end
    expect(page).to have_css('[data-conversation-people-panel] [data-participant-name]', text: 'Dora Neu')
    expect(people_of(conversation)).to include(dora.id)

    remove_gus = "[data-conversation-participant='#{gus.id}'] [data-participant-remove]"
    accept_confirm(panel_key('confirm_remove', name: 'Gus Kunde')) { find(remove_gus).click }
    expect(page).to have_no_css("[data-conversation-participant='#{gus.id}']")
    expect(people_of(conversation)).not_to include(gus.id)

    within('[data-conversation-people-panel]') { click_on panel_key('close') }
    expect(page).to have_current_path(organisation_conversation_path(organisation, conversation))
    expect(page).to have_css('[data-conversation-people]', text: 'Dora Neu')
  end

  describe 'on a phone' do
    before do
      page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                            deviceScaleFactor: 1, mobile: true)
    end

    # The browser outlives the example: without this every later spec runs on a phone.
    after do
      page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
      page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: false)
    end

    it 'has the same "···" and "+ Person" on the page of the conversation' do
      sign_in ada
      visit organisation_conversation_path(organisation, conversation, viewport: 'mobile')
      expect(page).to have_css('.mobile-bottom-bar')

      choose_in_menu('mute')
      expect(page).to have_css('[data-conversation-muted]')
      expect(conversation.muted_by?(ada)).to be(true)

      find('[data-conversation-add-person]').click
      within('[data-conversation-people-panel]') do
        select 'Dora Neu', from: panel_key('add_label')
        click_on panel_key('add')
      end
      expect(page).to have_css('[data-conversation-people]', text: 'Dora Neu')
      expect(people_of(conversation)).to include(dora.id)
    end
  end

  describe 'above the organisations' do
    let(:south) { create(:organisation, name: 'Suedhang AG') }

    before do
      ActsAsTenant.with_tenant(south) do
        south_role = create(:role, organisation: south, title: Role::ACCOUNT_ADMIN_TITLE)
        [ada, ben, gus].each { |user| create(:membership, user: user, organisation: south, role: south_role, active: true) }
      end
    end

    it 'archives from the lane of the list, and the row leaves "Alle" for "Archiviert"' do
      south_conversation = start(south)
      sign_in ada
      visit all_conversations_path(conversation: south_conversation.id)
      expect(page).to have_css(row(south_conversation))

      within('#ticket_pane') { choose_in_menu('archive') }
      expect(page).to have_css('[data-conversation-archived]')
      expect(page).to have_no_css(row(south_conversation))
      expect(ActsAsTenant.with_tenant(south) { south_conversation.archived_by?(ada) }).to be(true)

      click_on I18n.t('views.organisations.conversations.index.tabs.archived')
      expect(page).to have_css(row(south_conversation))
    end
  end
end
