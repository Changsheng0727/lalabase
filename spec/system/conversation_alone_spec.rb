# frozen_string_literal: true

require 'rails_helper'

# What:  a conversation nobody else reads any more, with two browsers and real
#        clicks: a member is removed from the organisation while the other one
#        has the conversation open.
# Why:   the request specs pin what the pages say. This pins that an open page
#        follows by itself: the entry arrives with the live signal, the notice
#        stands above the reply field, the field is locked and keeps its draft,
#        the removed member's own page leaves, and "Person hinzufügen" opens the
#        panel of the head without leaving the address, offers an account admin,
#        and the field opens again with the draft once that admin is added. A
#        conversation whose only invitation expired is alone as well, and opens
#        again with the answer of "Erneut einladen".
# How:   Ada, an account admin, writes with Gus, a member. Dora, a second account
#        admin who takes no part, removes Gus through the door of the members
#        page (RemoveMembershipService).
RSpec.describe 'A conversation nobody else reads', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:gus) { create(:user, first_name: 'Gus', last_name: 'Kunde') }
  let(:dora) { create(:user, first_name: 'Dora', last_name: 'Admin') }
  let(:conversation) do
    result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                            params: { body: 'Das Angebot steht.', recipient_ids: [gus.id] })
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [ada, dora].each { |user| create(:membership, user: user, organisation: organisation, role: admin_role, active: true) }
    create(:membership, user: gus, organisation: organisation, role: member_role, active: true)
    conversation
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def gone_line = I18n.t('views.organisations.conversations.show.system_entries.membership_ended', name: 'Gus Kunde')
  def panel_key(key) = I18n.t("views.organisations.conversation_participants.panel.#{key}")
  def look_at_the_tab_again = page.execute_script('document.dispatchEvent(new Event("visibilitychange"))')
  def reply_field = find_field('conversation_reply', disabled: :all)

  def open_conversation(user)
    sign_in user
    visit organisation_conversation_path(organisation, conversation)
    expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')
  end

  it 'locks the field of the one who is left, keeps the draft, and opens it again once an admin is added' do
    Capybara.using_session(:gus) { open_conversation(gus) }
    open_conversation(ada)
    expect(page).to have_no_css('[data-conversation-alone]')
    expect(page).to have_no_css('fieldset[data-conversation-head-target="field"][disabled]')
    reply_field.set('Ein Entwurf, der bleibt')

    removed = RemoveMembershipService.new(membership: Membership.find_by!(user_id: gus.id, organisation_id: organisation.id),
                                          admin: dora).call
    expect(removed).to be(true)

    # The entry arrives by itself, and with it the notice; the field locks and keeps the draft.
    expect(page).to have_css('#conversation_posts', text: gone_line)
    within('[data-conversation-alone]') do
      expect(page).to have_css('.inbox-lane-notice__title', exact_text: gone_line)
      expect(page).to have_text(I18n.t('views.organisations.conversations.alone.add_someone'))
    end
    expect(page).to have_css('fieldset[data-conversation-head-target="field"][disabled]')
    expect(reply_field).to be_disabled
    expect(reply_field.value).to eq('Ein Entwurf, der bleibt')
    expect(page).to have_css('[data-conversation-alone-hint]', text: I18n.t('services.actors.conversations.alone'))
    expect(page).to have_no_css('#conversation-composer-hint')

    # The page of the one who was removed leaves at its next question.
    Capybara.using_session(:gus) do
      look_at_the_tab_again
      expect(page).to have_no_css('#conversation_reply', wait: 10)
      expect(page).to have_no_text('Ein Entwurf')
    end

    # "Person hinzufügen" asks for the panel of the head; the address stays.
    within('[data-conversation-alone]') { click_on I18n.t('views.organisations.conversations.head.add_person_label') }
    within('[data-conversation-people-panel]') do
      expect(page).to have_select(panel_key('add_label'), with_options: ['Dora Admin'])
      select 'Dora Admin', from: panel_key('add_label')
      click_on panel_key('add')
    end
    expect(page).to have_current_path(organisation_conversation_path(organisation, conversation))

    expect(page).to have_css('[data-conversation-people]', text: 'Dora Admin')
    expect(page).to have_no_css('[data-conversation-alone]')
    expect(page).to have_no_css('fieldset[data-conversation-head-target="field"][disabled]')
    expect(reply_field).not_to be_disabled
    expect(reply_field.value).to eq('Ein Entwurf, der bleibt')
    expect(page).to have_css('#conversation-composer-hint')

    reply_field.send_keys(:enter)
    expect(page).to have_css('#conversation_posts [data-conversation-post-body]', text: 'Ein Entwurf, der bleibt')
    expect(ConversationPost.where(conversation_id: conversation.id, kind: 'message').order(:position).last.user_id).to eq(ada.id)
  end

  # The answer of "Erneut einladen" is the waiting line; the notice and the field follow it.
  it 'opens the field once an expired invitation is sent again' do
    invitations = 'views.organisations.conversations.invitations'
    result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                            params: { title: 'Angebot', body: 'Hallo.', invite_emails: ['gast.neu@example.com'] })
    waiting = result.success? ? result.resource : raise(result.errors.to_s)
    Invitation.where(email: 'gast.neu@example.com').update_all(sent_at: 4.days.ago)
    ConversationInvitation.where(conversation_id: waiting.id).update_all(sent_at: 4.days.ago)
    sign_in ada
    visit organisation_conversation_path(organisation, waiting)
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')

    within('[data-conversation-alone]') do
      expect(page).to have_css('.inbox-lane-notice__title', exact_text: I18n.t('views.organisations.conversations.alone.nobody'))
    end
    expect(reply_field).to be_disabled

    find('[data-conversation-waiting] li').click_button(I18n.t("#{invitations}.resend"))

    expect(page).to have_css('[data-conversation-waiting] li', text: I18n.t("#{invitations}.waiting", address: 'gast.neu@example.com', until: '').strip)
    expect(page).to have_no_css('[data-conversation-alone]')
    expect(reply_field).not_to be_disabled
    expect(page).to have_current_path(organisation_conversation_path(organisation, waiting))
    reply_field.set('Jetzt geht es weiter')
    expect(reply_field.value).to eq('Jetzt geht es weiter')
  end
end
