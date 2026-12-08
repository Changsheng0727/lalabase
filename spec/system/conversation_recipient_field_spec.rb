# frozen_string_literal: true

require 'rails_helper'

# "An" of the form that starts a conversation, in a browser: a people field
# (Neo::PeopleFieldComponent). Until 2026-12-08 it was a search field above a list of
# checkboxes; typing only hid rows of that list, which read as a field that does nothing.
# What the browser adds to the component spec and to the rules
# (spec/javascript/lib/people_field.test.js):
# * focus opens the list of the people below the field, typing narrows it, and the first
#   row is marked so that Enter takes it; the arrow keys move the mark;
# * a taken person is a chip in the field and leaves the list; Backspace in the empty
#   field and the chip's ✕ take them out again;
# * Enter in the field never sends the form;
# * a typed name that is no chip stops "Senden", and the field says why: text in the
#   field is not sent, and a recipient must not be lost without a word;
# * Escape closes the list and leaves the lane with its draft alone;
# * a person is found by their whole name where the reader's spelling shortens it.
RSpec.describe 'Choosing the people of a new conversation', type: :system do
  let(:north) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:bea) { create(:user, first_name: 'Bea', last_name: 'Beispiel', email: 'bea@example.com', email_visibility: 'login') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:clara) { create(:user, first_name: 'Clara', last_name: 'Muster') }
  let(:texts) { 'components.neo_people_field' }

  before do
    Prosopite.pause
    switch_conversations(on: false)
    ActsAsTenant.with_tenant(north) do
      role = create(:role, organisation: north, title: Role::ACCOUNT_ADMIN_TITLE)
      [ada, bea, ben, clara].each { |user| create(:membership, user: user, organisation: north, role: role, active: true) }
    end
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def field = find_by_id('conversation_recipient_search')
  def list = '[data-neo-people-field-target="dropdown"]'
  def status = '[data-neo-people-field-target="status"]'
  def marked = '[data-people-field-option][aria-selected="true"]'
  def chips = '[data-neo-people-field-target="chips"] [data-people-field-chip]'

  # The rows the open list shows, from top to bottom, as ids.
  def listed
    expect(page).to have_css(list, visible: true)
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll('[data-people-field-option]'))
        .filter((row) => row.offsetParent !== null).map((row) => row.dataset.value)
    JS
  end

  def open_form
    sign_in ada
    visit new_organisation_conversation_path(north)
    wait_for_stimulus('[data-controller~="neo-people-field"]', 'neo-people-field')
  end

  def participants_of(conversation)
    ActsAsTenant.with_tenant(north) { conversation.conversation_participants.pluck(:user_id) }
  end

  it 'opens the list on focus, narrows it while typing, and takes the marked row as a chip' do
    open_form
    expect(page).to have_css(list, visible: :hidden)

    # Everybody one may write to, in the order of the form; never oneself.
    field.click
    expect(listed).to eq([bea.id, ben.id, clara.id])
    expect(field['aria-expanded']).to eq('true')
    expect(page).to have_no_css(marked)
    # A row names the address the person shows.
    expect(find(people_field_option(bea))).to have_text('bea@example.com')

    # Typing narrows the list and marks its first row for Enter; the arrow keys move the mark.
    field.send_keys('be')
    expect(listed).to eq([bea.id, ben.id])
    expect(page).to have_css("#{people_field_option(bea)}[aria-selected='true']")
    expect(field['aria-activedescendant']).to eq(find(people_field_option(bea))[:id])
    field.send_keys(:down)
    expect(page).to have_css("#{people_field_option(ben)}[aria-selected='true']")
    expect(page).to have_css(marked, count: 1)

    # Enter takes the marked row and sends nothing: a chip, an empty field, the list shut.
    field.send_keys(:enter)
    expect(page).to have_css(people_field_chip(ben), text: 'Ben Leser')
    expect(field.value).to eq('')
    expect(page).to have_css(list, visible: :hidden)
    expect(page).to have_current_path(new_organisation_conversation_path(north))
    expect(page).to have_css('#conversation_recipient_search:focus')

    # The chosen left the list. Their name finds nobody new, and the list says so.
    field.click
    expect(listed).to eq([bea.id, clara.id])
    field.send_keys('ben')
    expect(page).to have_css(status, visible: true, text: I18n.t("#{texts}.chosen"))
    field.set('zzz')
    expect(page).to have_css(status, visible: true, text: I18n.t("#{texts}.empty"))

    # A click takes a row as well; the chip's cross and Backspace in the empty field take people out.
    field.set('')
    pick_person(clara)
    expect(page).to have_css(chips, count: 2)
    find("#{people_field_chip(ben)} button").click
    expect(page).to have_no_css(people_field_chip(ben))
    expect(page).to have_css('#conversation_recipient_search:focus')
    field.send_keys(:backspace)
    expect(page).to have_no_css(chips)
    field.click
    expect(listed).to eq([bea.id, ben.id, clara.id])
  end

  it 'starts the conversation with the people who stand in the field, and with nobody else' do
    open_form
    pick_person(ben)
    pick_person(clara)
    find("#{people_field_chip(clara)} button").click
    expect(page).to have_css(chips, count: 1)

    find_by_id('conversation_body').set('Hallo Ben.')
    find('#new_conversation_form button[type="submit"]').click

    expect(page).to have_css('[data-conversation-post-body]', text: 'Hallo Ben.', wait: 10)
    conversation = ActsAsTenant.with_tenant(north) { Conversation.sole }
    expect(participants_of(conversation)).to contain_exactly(ada.id, ben.id)
  end

  it 'does not send while a typed name is no chip, and says why' do
    open_form
    find_by_id('conversation_body').set('Hallo Ben.')
    field.send_keys('Ben')
    expect(page).to have_css("#{people_field_option(ben)}[aria-selected='true']")

    find('#new_conversation_form button[type="submit"]').click
    expect(field.evaluate_script('this.validationMessage')).to eq(I18n.t("#{texts}.pending"))
    expect(page).to have_current_path(new_organisation_conversation_path(north))
    expect(ActsAsTenant.with_tenant(north) { Conversation.count }).to eq(0)

    # Taken, the name is a chip and the form goes.
    field.send_keys(:enter)
    expect(page).to have_css(people_field_chip(ben))
    expect(field.evaluate_script('this.validationMessage')).to eq('')
    find('#new_conversation_form button[type="submit"]').click
    expect(page).to have_css('[data-conversation-post-body]', text: 'Hallo Ben.', wait: 10)
  end

  it "finds a person by the whole name where the reader's spelling shortens it" do
    ada.update!(preferences: { 'name_display' => 'initial_last' })
    open_form

    field.send_keys('ben')
    expect(listed).to eq([ben.id])
    expect(find(people_field_option(ben))).to have_text('B. Leser')
  end

  # The form in the lane of the list of the conversations: Escape belongs to the list of
  # the field while it is open, and only the next one reaches the lane, which asks about
  # the draft before it closes.
  it 'closes its list with Escape and leaves the lane and its draft alone' do
    sign_in ada
    visit organisation_conversations_path(north, new: 'conversation')
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    wait_for_stimulus('[data-controller~="neo-people-field"]', 'neo-people-field')
    find_by_id('conversation_body').set('Ein Entwurf')

    field.click
    expect(page).to have_css(list, visible: true)
    field.send_keys(:escape)
    expect(page).to have_css(list, visible: :hidden)
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    expect(find_by_id('conversation_body').value).to eq('Ein Entwurf')

    dismiss_confirm { field.send_keys(:escape) }
    expect(page).to have_css('#ticket_pane #new_conversation_form')
    expect(find_by_id('conversation_body').value).to eq('Ein Entwurf')
  end

  # The field takes Escape only while its list stands on screen and the key is pressed in
  # the field. The focus on a chip's ✕ closes the list, and a list with nothing to show
  # (everybody is a chip) takes no Escape either: the first Escape reaches the lane.
  describe 'Escape where the list does not stand' do
    def open_lane
      sign_in ada
      visit organisation_conversations_path(north, new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')
      wait_for_stimulus('[data-controller~="neo-people-field"]', 'neo-people-field')
      find_by_id('conversation_body').set('Ein Entwurf')
    end

    it 'reaches the lane from the ✕ of a chip' do
      open_lane
      pick_person(ben)
      field.click
      expect(page).to have_css(list, visible: true)

      field.send_keys(%i[shift tab])
      expect(page).to have_css("#{people_field_chip(ben)} button:focus")
      expect(page).to have_css(list, visible: :hidden)
      dismiss_confirm { page.send_keys(:escape) }
      expect(find_by_id('conversation_body').value).to eq('Ein Entwurf')
    end

    it 'reaches the lane from the field while nobody is left to list' do
      open_lane
      [bea, ben, clara].each { |person| pick_person(person) }
      field.click
      expect(page).to have_css(list, visible: :hidden)

      dismiss_confirm { field.send_keys(:escape) }
      expect(find_by_id('conversation_body').value).to eq('Ein Entwurf')
    end
  end

  # The arrow key that opens a closed list shows the mark Enter would take, and moves it
  # only once the list stands.
  it 'opens a closed list with the arrow key on the row that was marked' do
    open_form
    field.send_keys('be')
    expect(page).to have_css("#{people_field_option(bea)}[aria-selected='true']")
    field.send_keys(:escape)
    expect(page).to have_css(list, visible: :hidden)

    field.send_keys(:down)
    expect(page).to have_css(list, visible: true)
    expect(page).to have_css("#{people_field_option(bea)}[aria-selected='true']")
    field.send_keys(:down)
    expect(page).to have_css("#{people_field_option(ben)}[aria-selected='true']")
  end

  # A held Backspace that empties the field must not go on through the chips: only a
  # press of its own takes the last one out.
  it 'takes no chip out with the repeat of a held Backspace' do
    open_form
    pick_person(ben)
    pick_person(clara)
    field.execute_script(<<~JS)
      this.dispatchEvent(new KeyboardEvent('keydown', { key: 'Backspace', repeat: true, bubbles: true, cancelable: true }))
    JS
    expect(page).to have_css(chips, count: 2)

    field.send_keys(:backspace)
    expect(page).to have_no_css(people_field_chip(clara))
    expect(page).to have_css(chips, count: 1)
  end

  # An input method (Japanese, Chinese, Korean) takes Enter to finish the word, and the
  # arrow keys to choose among its candidates: while it composes, the field takes no key.
  it 'leaves the keys of an input method alone while it composes' do
    open_form
    field.send_keys('be')
    expect(page).to have_css("#{people_field_option(bea)}[aria-selected='true']")

    %w[ArrowDown Enter].each do |key|
      field.execute_script(<<~JS, key)
        this.dispatchEvent(new KeyboardEvent('keydown', { key: arguments[0], isComposing: true, bubbles: true, cancelable: true }))
      JS
    end
    expect(page).to have_css("#{people_field_option(bea)}[aria-selected='true']")
    expect(page).to have_no_css(chips)
    expect(field.value).to eq('be')
  end
end
