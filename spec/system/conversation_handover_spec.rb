# frozen_string_literal: true

require 'rails_helper'

# What:  the way of a member who is asked to hand over their conversations, with real
#        clicks: the row in the inbox, the handover list, "Übergeben …", the
#        participants panel in the lane, an admin added, the list empty.
# Why:   the request specs pin each answer on its own. This pins that they lead into
#        each other: the row leads to the list, a row of the list opens the
#        conversation with the panel open, and once somebody is added the list asks
#        for its rows again (X-Conversation-Changed) and the conversation leaves it.
# How:   Ada, an account admin, asks Ben, a member, through the actor of the members
#        page. Eva, a second admin, started two conversations with Ben: one with Ben
#        alone (it is handed over) and one Dora reads as well (two others stay
#        without Ben, so it is no row of the list).
RSpec.describe 'Handing over the conversations', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Admin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Mitglied') }
  let(:dora) { create(:user, first_name: 'Dora', last_name: 'Admin') }
  let(:eva) { create(:user, first_name: 'Eva', last_name: 'Admin') }
  let(:handover) { 'views.organisations.conversations.handover' }

  def start(title:, recipients:)
    result = Actors::StartConversation.call(organisation: organisation, current_user: eva,
                                            params: { title: title, body: 'Hallo.', recipient_ids: recipients.map(&:id) })
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  def panel_key(key) = I18n.t("views.organisations.conversation_participants.panel.#{key}")
  def row(conversation) = "#conversation_row_#{conversation.id}"

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [ada, dora, eva].each { |user| create(:membership, user: user, organisation: organisation, role: admin_role, active: true) }
    ben_membership = create(:membership, user: ben, organisation: organisation, role: member_role, active: true)
    @short = start(title: 'Angebot', recipients: [ben])
    @shared = start(title: 'Team', recipients: [ben, dora])
    result = Actors::RequestConversationHandover.call(membership: ben_membership, current_user: ada)
    raise result.errors.to_s unless result.success?

    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  it 'leads from the row of the inbox to the list, hands the conversation over to an admin, and ends empty' do
    sign_in ben
    visit organisation_notifications_path(organisation)
    request_words = I18n.t('views.organisations.notifications.handover_request')
    expect(page).to have_text(request_words)

    find('a', text: request_words, match: :first).click
    # open adds where the reader came from (from_notification, source), as for every row.
    expect(page).to have_current_path(organisation_conversations_path(organisation), ignore_query: true)
    expect(Rack::Utils.parse_query(URI(page.current_url).query)).to include('handover' => '1')
    expect(page).to have_css('[data-handover-sentence]', text: I18n.t("#{handover}.sentence"))
    expect(page).to have_css(row(@short), text: 'Angebot')
    expect(page).to have_no_css(row(@shared))
    within(row(@short)) { expect(page).to have_css('[data-handover-action]', text: I18n.t("#{handover}.action")) }

    wait_for_stimulus("#{row(@short)} a", 'list-row')
    find("#{row(@short)} a").click
    within('#ticket_pane') do
      within('[data-conversation-people-panel]') do
        expect(page).to have_select(panel_key('add_label'), with_options: ['Dora Admin'])
        select 'Dora Admin', from: panel_key('add_label')
        click_on panel_key('add')
      end
      expect(page).to have_css('[data-conversation-people]', text: 'Dora Admin')
    end

    expect(page).to have_no_css(row(@short))
    expect(page).to have_css('[data-handover-empty]', text: I18n.t("#{handover}.empty_title"))
    expect(Rack::Utils.parse_query(URI(page.current_url).query)).to include('handover' => '1')
    expect(ConversationParticipant.where(conversation_id: @short.id).pluck(:user_id)).to include(dora.id)
  end
end
