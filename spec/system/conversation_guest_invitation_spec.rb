# frozen_string_literal: true

require 'rails_helper'

# Inviting an address from the form that starts a conversation, in a browser: the form of
# an organisation, the form above the organisations ("Alle Nachrichten") and the form on a
# phone. What the browser adds to the request spec
# (spec/requests/organisations/conversation_guest_invitations_spec.rb: who invites, what is
# written, the same answer for every address):
# * typing in "An" (a people field, spec/system/conversation_recipient_field_spec.rb)
#   narrows the list of the people and offers a full address that matches nobody listed as
#   its last row, "… einladen, als Gast, ohne Projekte"; a click or Enter turns it into a
#   dashed chip "Einladung", and Enter never sends the form;
# * while a chip stands, a sentence above "Senden" says that an invitation makes a
#   membership; it goes with the last chip;
# * the sent conversation says whom it waits for and until when, and "Erneut einladen"
#   draws that line again without touching the reply field;
# * above the organisations, a change of "In" to an organisation where the person may not
#   invite drops the chip, says so, and takes the sentence away.
RSpec.describe 'Inviting an address into a conversation', type: :system do
  let(:north) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:south) { create(:organisation, :conversations_enabled, name: 'Suedhang AG') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser', email: 'ben.leser@example.com') }
  let(:address) { 'gast.neu@example.com' }
  let(:invitations) { 'views.organisations.conversations.invitations' }

  before do
    Prosopite.pause
    switch_conversations(on: false)
    ActsAsTenant.with_tenant(north) do
      role = create(:role, organisation: north, title: Role::ACCOUNT_ADMIN_TITLE)
      [ada, ben].each { |user| create(:membership, user: user, organisation: north, role: role, active: true) }
    end
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def field = find_by_id('conversation_recipient_search')
  # The field of a part of the form that takes addresses: the part of an organisation
  # where the person may not invite has a field as well, without the offer row.
  def invite_field = '[data-controller~="neo-people-field"]:has([data-neo-people-field-target="offer"])'
  def offer = '[data-neo-people-field-target="offer"]'
  def chips = '[data-neo-people-field-target="chips"] [data-people-field-chip="address"]'
  def note = '[data-conversation-invite-note]'
  def waiting_line = '[data-conversation-waiting] li'

  # The end of the period the line shows: the one of the conversation the invitation was
  # sent for (its link row), in the zone of Ada, who reads the page in every example
  # (ReaderTimeZone), on the page and in the answer of "Erneut einladen" alike.
  def until_text(invitation)
    row = ActsAsTenant.with_tenant(invitation.organisation) { ConversationInvitation.find_by!(invitation: invitation) }
    I18n.l(row.expires_at.in_time_zone(ada.time_zone), format: :short)
  end

  def invitation_of(organisation) = ActsAsTenant.with_tenant(organisation) { Invitation.find_by!(email: address) }

  # Offered as an invitation, then taken as a chip; the field is empty again.
  def invite(typed, by: :click)
    field.set(typed)
    expect(page).to have_css(offer, visible: true, text: I18n.t("#{invitations}.offer", address: address))
    by == :click ? find(offer).click : field.send_keys(:enter)
    expect(page).to have_css(chips, text: address)
    expect(field.value).to eq('')
  end

  it 'turns a typed address into a dashed chip, says what an invitation makes, and the conversation waits for it' do
    sign_in ada
    visit new_organisation_conversation_path(north)
    wait_for_stimulus(invite_field, 'neo-people-field')
    expect(page).to have_css(note, visible: :hidden)

    # A name narrows the people and offers nothing; so does the address a listed person shows.
    field.set('Ben')
    expect(page).to have_css(people_field_option(ben), visible: true)
    expect(page).to have_css(offer, visible: :hidden)
    field.set('ben.leser@example.com')
    expect(page).to have_css(offer, visible: :hidden)
    field.set('gast.neu@example')
    expect(page).to have_css(offer, visible: :hidden)
    # Nor the person's own address: the list leaves them out, the offer does too.
    field.set(ada.email.upcase)
    expect(page).to have_css(offer, visible: :hidden)

    invite(' Gast.Neu@Example.com ')
    chip = find(chips)
    expect(chip).to have_text(I18n.t("#{invitations}.chip"))
    expect(chip.evaluate_script('getComputedStyle(this).borderTopStyle')).to eq('dashed')
    expect(page).to have_css(note, visible: true, text: I18n.t("#{invitations}.note"))
    expect(page).to have_css(offer, visible: :hidden)

    # The chip goes, and the sentence with it; Enter takes the offer again and sends nothing.
    chip.find('button').click
    expect(page).to have_no_css(chips)
    expect(page).to have_css(note, visible: :hidden)
    invite(address, by: :enter)
    expect(page).to have_css(note, visible: true)
    expect(page).to have_current_path(new_organisation_conversation_path(north))

    find_by_id('conversation_body').set('Hallo, hier die Unterlagen.')
    find('#new_conversation_form button[type="submit"]').click

    expect(page).to have_css(waiting_line, wait: 10)
    invitation = invitation_of(north)
    expect(find(waiting_line).text.squish)
      .to eq(I18n.t("#{invitations}.waiting", address: address, until: until_text(invitation)))
  end

  # Ben reads along: with nobody but an expired invitation, Ada would be alone, and her
  # reply field locked (spec/system/conversation_alone_spec.rb).
  it 'sends an expired invitation again from the line, and leaves the draft in the reply field' do
    conversation = ActsAsTenant.with_tenant(north) do
      result = Actors::StartConversation.call(organisation: north, current_user: ada,
                                              params: { title: 'Angebot', body: 'Hallo.', recipient_ids: [ben.id],
                                                        invite_emails: [address] })
      result.success? ? result.resource : raise(result.errors.to_s)
    end
    invitation_of(north).update_column(:sent_at, 4.days.ago)
    ActsAsTenant.with_tenant(north) { ConversationInvitation.where(conversation: conversation).update_all(sent_at: 4.days.ago) }
    sign_in ada
    visit organisation_conversation_path(north, conversation)

    expect(find(waiting_line).text.squish)
      .to eq("#{I18n.t("#{invitations}.expired", address: address)} #{I18n.t("#{invitations}.resend")}")
    find_by_id('conversation_reply').set('Ein Entwurf')
    find(waiting_line).click_button(I18n.t("#{invitations}.resend"))

    # The line drawn again (the button is disabled while its form is under way, so its
    # absence alone says nothing yet).
    expect(page).to have_css(waiting_line, text: I18n.t("#{invitations}.waiting", address: address, until: '').strip)
    expect(page).to have_no_button(I18n.t("#{invitations}.resend"), disabled: :all)
    expect(find(waiting_line).text.squish)
      .to eq(I18n.t("#{invitations}.waiting", address: address, until: until_text(invitation_of(north))))
    expect(find_by_id('conversation_reply').value).to eq('Ein Entwurf')
    expect(invitation_of(north).sent_at).to be > 1.minute.ago
  end

  describe 'above the organisations' do
    before do
      ActsAsTenant.with_tenant(south) do
        admin = create(:membership, user: ben, organisation: south, role: create(:role, organisation: south, title: Role::ACCOUNT_ADMIN_TITLE),
                                    active: true)
        create(:membership, user: ada, organisation: south, role: Role.guest_for(south), active: true) if admin
      end
    end

    it 'invites where "In" lets the person invite, and drops the chip and the sentence where it does not' do
      sign_in ada
      visit all_conversations_path(new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')

      select 'Nord GmbH', from: 'conversation_in'
      wait_for_stimulus(invite_field, 'neo-people-field')
      invite(address)
      expect(page).to have_css(note, visible: true)

      # A guest in the other organisation: the chip does not come along, the form says so.
      select 'Suedhang AG', from: 'conversation_in'
      dropped = I18n.t("#{invitations}.dropped", count: 1, addresses: address, organisation: 'Suedhang AG')
      expect(page).to have_css('[data-conversation-invites-dropped]', text: dropped)
      expect(page).to have_no_css(chips)
      expect(page).to have_css(offer, visible: :hidden, count: 0)
      expect(page).to have_css(note, visible: :hidden)

      # Back: the part of Nord stands once its offer does (the part of the other has none).
      select 'Nord GmbH', from: 'conversation_in'
      expect(page).to have_css(offer, visible: :hidden)
      wait_for_stimulus(invite_field, 'neo-people-field')
      invite(address)
      find_by_id('conversation_body').set('Von oben eingeladen')
      find('#new_conversation_form button[type="submit"]').click

      expect(page).to have_css("#ticket_pane #{waiting_line}", wait: 10)
      expect(find("#ticket_pane #{waiting_line}").text.squish)
        .to eq(I18n.t("#{invitations}.waiting", address: address, until: until_text(invitation_of(north))))
    end

    # In an organisation where the person may neither invite nor write to anybody, the part
    # of the form has no field at all, so no field says who stands in it: the form asks the
    # part it loaded itself.
    it 'takes the sentence away where "In" has no field' do
      west = create(:organisation, :conversations_enabled, name: 'Westwind KG')
      ActsAsTenant.with_tenant(west) { create(:membership, user: ada, organisation: west, role: Role.guest_for(west), active: true) }
      sign_in ada
      visit all_conversations_path(new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')

      select 'Nord GmbH', from: 'conversation_in'
      wait_for_stimulus(invite_field, 'neo-people-field')
      invite(address)
      expect(page).to have_css(note, visible: true)

      select 'Westwind KG', from: 'conversation_in'
      dropped = I18n.t("#{invitations}.dropped", count: 1, addresses: address, organisation: 'Westwind KG')
      expect(page).to have_css('[data-conversation-invites-dropped]', text: dropped)
      expect(page).to have_no_css('[data-controller~="neo-people-field"]')
      expect(page).to have_css(note, visible: :hidden)
    end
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

    it 'takes an address as a chip in the form of its own page, and the conversation waits for it' do
      sign_in ada
      visit new_organisation_conversation_path(north, viewport: 'mobile')
      wait_for_stimulus(invite_field, 'neo-people-field')

      invite(address)
      expect(page).to have_css(note, visible: true)
      find_by_id('conversation_body').set('Vom Telefon eingeladen')
      find('#new_conversation_form button[type="submit"]').click

      expect(page).to have_css(waiting_line, wait: 10)
      expect(find(waiting_line).text.squish)
        .to eq(I18n.t("#{invitations}.waiting", address: address, until: until_text(invitation_of(north))))
    end
  end
end
