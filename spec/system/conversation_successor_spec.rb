# frozen_string_literal: true

require 'rails_helper'

# What:  a successor proposed by an account admin, with real clicks in three
#        browsers: the admin proposes on the members page, the person who is
#        alone in a conversation agrees in the notice above the reply field, and
#        the successor reads the whole history.
# Why:   the request specs pin each answer. This pins the walk: the admin's page
#        names no conversation, the proposal reaches the open notice at the next
#        draw, "Zustimmen" opens the reply field without leaving the page, the
#        entry names who proposed and who agreed, and the successor reads what was
#        written before they came. "Ablehnen" leaves the field locked.
# How:   Ada and Ben (members who share a project) write; Ben is deactivated, so
#        Ada is alone. Paula, an account admin who takes no part, proposes Cleo.
#        The job of the proposal runs from its queue after Paula's answer.
RSpec.describe 'A successor proposed for a conversation', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }

  let!(:paula) { person('Paula', 'Admin', admin_role) }
  let!(:ada) { person('Ada', 'Autorin', member_role, projects: [project]) }
  let!(:ben) { person('Ben', 'Leser', member_role, projects: [project]) }
  let!(:cleo) { person('Cleo', 'Clausen', member_role) }

  let(:first_text) { 'Vertraulich-Okapi: das Angebot steht.' }
  let!(:conversation) do
    in_org do
      result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                              params: { title: 'Budget-Giraffe', body: first_text, recipient_ids: [ben.id] })
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  around { |example| with_test_queue_adapter { example.run } }

  before do
    Prosopite.pause
    Membership.find_by!(user_id: ben.id, organisation_id: organisation.id).update_columns(active: false)
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def person(first_name, last_name, role, projects: [])
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      projects.each { |each| create(:project_permission, user: user, project: each, tickets_access: 'read_write') }
    end
    user
  end

  def succession_key(key) = I18n.t("member_management.succession.#{key}")
  def successor_key(key) = I18n.t("views.organisations.conversations.alone.successor.#{key}")
  def reply_field = find_field('conversation_reply', disabled: :all)

  def open_conversation(user)
    sign_in user
    visit organisation_conversation_path(organisation, conversation)
    expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')
  end

  # Paula's walk: the "···" of the members page, the page below it, a candidate
  # and "Vorschlagen". Her answer names no conversation; the job runs after it.
  def propose_cleo
    Capybara.using_session(:paula) do
      sign_in paula
      visit organisation_memberships_path(organisation)
      within('[data-members-head-menu]') do
        find('summary').click
        click_on succession_key('menu')
      end
      expect(page).to have_current_path(new_organisation_conversation_succession_path(organisation))
      expect(page).to have_text(succession_key('nothing_told'))
      find('#conversation_succession_candidate_id').find("option[value='#{cleo.id}']").select_option
      click_on succession_key('submit')
      expect(page).to have_text(succession_key('proposed'))
      expect(page).to have_current_path(organisation_memberships_path(organisation))
      expect(page).to have_no_text('Budget-Giraffe')
    end
    expect(drain_enqueued_jobs).to be >= 1
  end

  it 'lets the one who is alone agree, opens the field, and the successor reads the history' do
    open_conversation(ada)
    expect(page).to have_css('[data-conversation-alone]')
    expect(page).to have_no_css('[data-conversation-successor-proposal]')
    expect(reply_field).to be_disabled

    propose_cleo

    # The open page shows the proposal at its next draw.
    visit organisation_conversation_path(organisation, conversation)
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')
    within('[data-conversation-successor-proposal]') do
      expect(page).to have_text('Paula Admin')
      expect(page).to have_text('Cleo Clausen')
    end
    expect(reply_field).to be_disabled
    within('[data-conversation-successor-proposal]') { click_on successor_key('accept') }

    entry = 'Cleo Clausen ist dabei · vorgeschlagen von Paula Admin, zugestimmt von Ada Autorin'
    expect(page).to have_css('#conversation_posts', text: entry)
    expect(page).to have_no_css('[data-conversation-alone]')
    expect(page).to have_no_css('[data-conversation-successor-proposal]')
    expect(page).to have_css('[data-conversation-people]', text: 'Cleo Clausen')
    expect(reply_field).not_to be_disabled
    reply_field.set('Jetzt geht es weiter')
    expect(reply_field.value).to eq('Jetzt geht es weiter')
    expect(page).to have_current_path(organisation_conversation_path(organisation, conversation))

    Capybara.using_session(:cleo) do
      open_conversation(cleo)
      expect(page).to have_css('#conversation_posts [data-conversation-post-body]', text: first_text)
      expect(page).to have_css('#conversation_posts', text: entry)
      expect(find_field('conversation_reply', disabled: :all)).not_to be_disabled
    end
  end

  it 'leaves the field locked when the one who is alone declines' do
    propose_cleo
    open_conversation(ada)
    expect(page).to have_css('[data-conversation-successor-proposal]', text: 'Cleo Clausen')

    within('[data-conversation-successor-proposal]') { click_on successor_key('decline') }

    expect(page).to have_no_css('[data-conversation-successor-proposal]')
    expect(page).to have_css('[data-conversation-alone]')
    expect(reply_field).to be_disabled
    expect(page).to have_no_css('[data-conversation-people]', text: 'Cleo Clausen')
    expect(in_org { ConversationParticipant.where(conversation_id: conversation.id, user_id: cleo.id).count }).to eq(0)
  end
end
