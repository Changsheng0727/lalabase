# frozen_string_literal: true

require 'rails_helper'

# What:  deleting a conversation from the "···" of its head, with real clicks, on
#        the desk (the lane beside the list) and on a phone.
# Why:   the request specs pin who may delete and what the answer is, the line
#        that says it is gone included. This pins what only a browser shows: the
#        item asks first and "no" keeps the conversation; "yes" leaves the frame
#        of the lane for the list, where the row is gone; and a second browser
#        with the conversation open can send nothing more into it.
# How:   Ada, an account admin, started a conversation with Ben; the state is
#        read from the database after each step. The line of the answer hides
#        itself after a moment, so it is read in the request spec, not here.
RSpec.describe 'Deleting a conversation', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }

  let(:conversation) { start('Budget Nord') }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def start(title)
    result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                            params: { title: title, body: 'Das Angebot steht.', recipient_ids: [ben.id] })
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  def stored?(of_conversation) = Conversation.exists?(of_conversation.id)
  def row(of_conversation) = "#conversation_row_#{of_conversation.id}"
  def question = I18n.t('views.confirm.delete_conversation')

  # A "no" at the question leaves the menu open: a second click would close it.
  def open_menu
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')
    find('[data-conversation-menu] summary').click unless page.has_css?('[data-conversation-menu][open]', wait: 0)
  end

  def delete_item
    find('[data-conversation-menu] .more-menu__items button.more-menu__danger',
         text: I18n.t('views.organisations.conversations.head.delete'))
  end

  def reply_with(text)
    field = find_by_id('conversation_reply')
    field.set(text)
    field.send_keys(:enter)
  end

  it 'asks first, keeps it on "no", and on "yes" leaves the lane for the list without it, while an open page of the other can send nothing more' do
    kept = start('Bleibt')
    conversation
    # Both sign in on quiet pages first: the test sign-in belongs to the next request.
    Capybara.using_session(:ben) do
      sign_in ben
      visit organisation_conversation_path(organisation, conversation)
      expect(page).to have_css('#conversation_reply')
    end
    sign_in ada
    visit organisation_conversations_path(organisation, conversation: conversation.id)
    expect(page).to have_css(row(conversation))

    open_menu
    dismiss_confirm(question) { delete_item.click }
    expect(page).to have_css(row(conversation))
    expect(stored?(conversation)).to be(true)

    open_menu
    accept_confirm(question) { delete_item.click }

    expect(page).to have_current_path(organisation_conversations_path(organisation))
    expect(page).to have_no_css(row(conversation))
    expect(page).to have_css(row(kept))
    expect(page).to have_no_css('[data-conversation-menu]')
    expect(stored?(conversation)).to be(false)

    Capybara.using_session(:ben) do
      reply_with('Noch schnell')
      expect(page).to have_no_css('#conversation_reply', wait: 10)
    end
    expect(ConversationPost.where(conversation_id: conversation.id)).to be_empty
    expect(stored?(kept)).to be(true)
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

    it 'has the same item on the page of the conversation, and lands on the list without it' do
      sign_in ada
      visit organisation_conversation_path(organisation, conversation, viewport: 'mobile')
      expect(page).to have_css('.mobile-bottom-bar')

      open_menu
      dismiss_confirm(question) { delete_item.click }
      expect(page).to have_current_path(organisation_conversation_path(organisation, conversation, viewport: 'mobile'))
      expect(stored?(conversation)).to be(true)

      open_menu
      accept_confirm(question) { delete_item.click }

      expect(page).to have_current_path(organisation_conversations_path(organisation))
      expect(page).to have_text(I18n.t('views.organisations.conversations.index.empty_title'))
      expect(stored?(conversation)).to be(false)
    end
  end
end
