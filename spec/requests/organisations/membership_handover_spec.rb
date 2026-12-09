# frozen_string_literal: true

require 'rails_helper'

# What:  the members page before somebody leaves: the fixed sentence at "remove" and
#        under the select of the access, and "Um Übergabe bitten" in the "···" of a
#        member, which writes a row into that member's inbox.
# Why:   an admin must not learn whether a member has conversations. So the sentence
#        stands for every member, without a number, and the request answers the same
#        for everybody: nothing on the page and nothing in an answer depends on the
#        conversations. Where conversations are off in the organisation, neither the
#        sentence nor the row exists.
# How:   requests of signed-in people. Pages are compared after normalising only what
#        differs between two requests in one state (measured first), and every refusal
#        stands beside a request that gets through.
RSpec.describe 'Handing over before leaving, on the members page', :ci_guard, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:other_organisation) { create(:organisation, name: 'Süd GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }

  # The account admin who asks.
  let!(:ada) { person('Ada', 'Admin', admin_role) }
  # A member who will take part in conversations.
  let!(:ben) { person('Ben', 'Berg', member_role) }
  # A second account admin, who starts the conversations of the examples.
  let!(:eva) { person('Eva', 'Erst', admin_role) }
  # A member without any conversation.
  let!(:cleo) { person('Cleo', 'Clausen', member_role) }
  # A guest.
  let!(:gus) { person('Gus', 'Gast', Role.guest_for(organisation)) }
  # A deactivated member.
  let!(:dirk) { person('Dirk', 'Dunkel', member_role, active: false) }
  # A member of another organisation only.
  let!(:olga) do
    user = create(:user, first_name: 'Olga', last_name: 'Ost')
    ActsAsTenant.with_tenant(other_organisation) do
      create(:membership, user: user, organisation: other_organisation,
                          role: create(:role, organisation: other_organisation), active: true)
    end
    user
  end

  before { Prosopite.pause } # the layout's render path repeats reads that are not this page's
  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role, active: true)
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org { create(:membership, user: user, organisation: organisation, role: role, active: active) }
    user
  end

  def membership_of(user, org = organisation)
    in_org(org) { Membership.find_by!(user_id: user.id, organisation_id: org.id) }
  end

  def members_page(**query) = organisation_memberships_path(organisation, **query)
  def page = Nokogiri::HTML(response.body)
  def row(user) = page.at_css("#membership_#{membership_of(user).id}")
  def sentence(user, locale = :de) = I18n.t('member_management.handover_first', name: user.full_name, locale: locale)

  # Conversations in which the member takes part, started by Eva.
  def give_conversations(user, count: 5)
    in_org do
      count.times do |number|
        result = Actors::StartConversation.call(
          organisation: organisation, current_user: eva,
          params: { title: "Rückfrage #{number}", body: 'Bitte prüfen.', recipient_ids: [user.id] }
        )
        raise result.errors.to_s unless result.success?
      end
    end
  end

  # What differs between two answers in one state (measured): the request forgery
  # tokens, the nonces of the scripts and the moment the session ends, which moves
  # with the second of the request. Nothing else is touched.
  def normalised(body)
    body.gsub(/(name="authenticity_token" value=")[^"]+"/, '\1TOKEN"')
        .gsub(/(data-session-timeout-expires-at-value=")[^"]+"/, '\1MOMENT"')
        .gsub(/(name="csrf-token" content=")[^"]+"/, '\1TOKEN"')
        .gsub(/nonce="[^"]+"/, 'nonce="NONCE"')
  end

  def handover_requests = in_org { Notification.where(event_type: 'system_message').count }

  describe 'the fixed sentence', :conversations_on do
    it 'stands in the remove question of the row and of the panel and under the hint of the access, in both languages' do
      sign_in ada
      get members_page(membership_id: membership_of(ben).id)

      expect(response).to have_http_status(:ok)
      question = I18n.t('member_management.confirm_remove', name: ben.full_name)
      in_row = row(ben).at_css('form[data-turbo-confirm]')['data-turbo-confirm']
      in_panel = page.at_css('.members-panel form[data-turbo-confirm]')['data-turbo-confirm']
      expect(in_row).to eq("#{question} #{sentence(ben)}")
      expect(in_panel).to eq("#{question} #{sentence(ben)}")
      expect(page.css('.members-panel [data-handover-first]').map { |line| line.text.strip }).to eq([sentence(ben)])

      get members_page(membership_id: membership_of(ben).id, locale: 'en')
      question = I18n.t('member_management.confirm_remove', name: ben.full_name, locale: :en)
      expect(row(ben).at_css('form[data-turbo-confirm]')['data-turbo-confirm']).to eq("#{question} #{sentence(ben, :en)}")
      expect(page.at_css('.members-panel form[data-turbo-confirm]')['data-turbo-confirm'])
        .to eq("#{question} #{sentence(ben, :en)}")
      expect(page.css('.members-panel [data-handover-first]').map { |line| line.text.strip }).to eq([sentence(ben, :en)])
    end

    it 'spells the name under the access as the viewer reads names, and keeps the full name in the question' do
      ada.update!(preferences: { 'name_display' => 'initial_last' })
      sign_in ada
      get members_page(membership_id: membership_of(ben).id)

      shown = I18n.t('member_management.handover_first', name: ben.display_name(mode: 'initial_last'))
      expect(page.css('.members-panel [data-handover-first]').map { |line| line.text.strip }).to eq([shown])
      question = I18n.t('member_management.confirm_remove', name: ben.full_name)
      expect(page.at_css('.members-panel form[data-turbo-confirm]')['data-turbo-confirm']).to eq("#{question} #{sentence(ben)}")
    end

    # The admin's own panel has the select of the access as well: the line would ask
    # them to ask themselves.
    it 'is not in the own panel of the admin, beside the panel of a member' do
      sign_in ada
      get members_page(membership_id: membership_of(ada).id)

      expect(response).to have_http_status(:ok)
      expect(page.at_css('.members-panel')).to be_present
      expect(page.css('.members-panel [data-handover-first]')).to be_empty

      get members_page(membership_id: membership_of(ben).id)
      expect(page.css('.members-panel [data-handover-first]').map { |line| line.text.strip }).to eq([sentence(ben)])
    end

    it 'stands for every member who can be removed, whatever they take part in' do
      give_conversations(ben)
      sign_in ada
      get members_page

      [ben, cleo, gus, dirk].each do |member|
        confirm = row(member).at_css('form[data-turbo-confirm]')['data-turbo-confirm']
        expect(confirm).to end_with(sentence(member)), "no sentence for #{member.first_name}"
      end
    end

    it 'is absent where conversations are off in the organisation, beside the same page where they are on' do
      sign_in ada
      get members_page(membership_id: membership_of(ben).id)
      expect(response.body).to include(CGI.escapeHTML(sentence(ben)))

      switch_conversations(on: false)
      get members_page(membership_id: membership_of(ben).id)

      expect(response).to have_http_status(:ok)
      expect(row(ben).at_css('form[data-turbo-confirm]')['data-turbo-confirm'])
        .to eq(I18n.t('member_management.confirm_remove', name: ben.full_name))
      expect(page.css('[data-handover-first]')).to be_empty
      expect(response.body).not_to include(CGI.escapeHTML(sentence(ben)))
    end

    it 'leaves the page the same for a member with no conversation and with five' do
      sign_in ada
      get members_page(membership_id: membership_of(ben).id)
      expect(page.css('.members-panel [data-handover-first]').map { |line| line.text.strip }).to eq([sentence(ben)])
      first = response.body
      get members_page(membership_id: membership_of(ben).id)
      expect(normalised(response.body)).to eq(normalised(first)) # two answers in one state

      give_conversations(ben)
      get members_page(membership_id: membership_of(ben).id)

      expect(response).to have_http_status(:ok)
      expect(normalised(response.body)).to eq(normalised(first))
    end
  end

  describe '"Um Übergabe bitten" in the "···" of a member', :conversations_on do
    def menu_entries(user) = row(user)&.css('.more-menu__items > *').to_a
    def request_entry(user) = row(user)&.at_css("form[action='#{organisation_membership_handover_request_path(organisation, membership_of(user))}']")

    it 'stands first in the menu of every active member but oneself, and nowhere where conversations are off' do
      give_conversations(ben)
      sign_in ada
      get members_page

      [ben, cleo, gus].each do |member|
        first_entry = menu_entries(member).first
        expect(first_entry.text.strip).to eq(I18n.t('member_management.request_handover')), "not first for #{member.first_name}"
        expect(request_entry(member)).to be_present
      end
      expect(menu_entries(ada)).to be_present
      expect(request_entry(ada)).to be_nil
      expect(menu_entries(dirk)).to be_present
      expect(request_entry(dirk)).to be_nil

      switch_conversations(on: false)
      get members_page
      expect(menu_entries(ben)).to be_present
      expect(response.body).not_to include(I18n.t('member_management.request_handover'))
    end

    it 'gives one answer for a member, a guest, somebody with and somebody without conversations' do
      give_conversations(ben)
      sign_in ada
      answers = [ben, cleo, gus, ben].map do |member|
        post organisation_membership_handover_request_path(organisation, membership_of(member))
        [response.status, response.location, flash[:notice]&.sub(member.full_name, 'NAME'), flash[:alert]]
      end

      expect(answers.uniq).to eq([[303, "http://www.example.com#{members_page}",
                                   I18n.t('member_management.handover_requested', name: 'NAME'), nil]])
      follow_redirect!
      expect(page.at_css('#members_workspace [role=status]').text.strip)
        .to eq(I18n.t('member_management.handover_requested', name: ben.full_name))
      # One row each: the second request of the day for Ben is the same answer and no row.
      expect(handover_requests).to eq(3)
    end

    it 'names the member in the notice as the viewer reads names' do
      ada.update!(preferences: { 'name_display' => 'initial_last' })
      sign_in ada
      post organisation_membership_handover_request_path(organisation, membership_of(ben))

      expect(response).to have_http_status(:see_other)
      expect(flash[:notice])
        .to eq(I18n.t('member_management.handover_requested', name: ben.display_name(mode: 'initial_last')))
    end

    # The entry stands in the "···" of a row of the list: the search, the order and an
    # open panel stay as they were, as after a change of a member.
    it 'leads back to the members list as it stood: the search, the order and the open panel' do
      state = { q: 'Berg', sort: 'name', direction: 'desc', membership_id: membership_of(cleo).id }
      sign_in ada
      get members_page(**state)
      form = request_entry(ben)
      sent = form.css('input[type=hidden]').to_h { |input| [input['name'], input['value']] }.except('authenticity_token')

      post form['action'], params: sent

      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{members_page(**state)}")
    end

    # Text values only: a list or a hash in the body is no state of the list and stays
    # out of the address the answer leads to.
    it 'leads back without a value of the list state that is no text' do
      sign_in ada
      post organisation_membership_handover_request_path(organisation, membership_of(ben)),
           params: { q: %w[Berg Moos], sort: { by: 'name' }, direction: 'desc' }

      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{members_page(direction: 'desc')}")
    end

    # Only the actor's refusal is the page's: anything else that went wrong is a 500
    # whose text stays in the log, never "not allowed".
    it 'answers an unexpected failure of the actor with a 500 and no refusal, beside a request that passes' do
      sign_in ada
      post organisation_membership_handover_request_path(organisation, membership_of(cleo))
      expect(response).to have_http_status(:see_other)

      failed = Actors::BaseActor::Result.new(success: false, errors: ['Kaputt-Gnu'], code: :internal_error)
      allow(Actors::RequestConversationHandover).to receive(:call).and_return(failed)
      post organisation_membership_handover_request_path(organisation, membership_of(ben))

      expect(response).to have_http_status(:internal_server_error)
      expect(flash[:alert]).to be_nil
      expect(response.body).not_to include('Kaputt-Gnu')

      # The actor's own refusal (it asks the policy again) is the page's refusal.
      refused = Actors::BaseActor::Result.new(success: false, errors: ['Kaputt-Gnu'], code: :forbidden)
      allow(Actors::RequestConversationHandover).to receive(:call).and_return(refused)
      post organisation_membership_handover_request_path(organisation, membership_of(ben))

      expect(response).to have_http_status(:found)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
    end

    it 'refuses a non-admin, oneself, a deactivated member, another organisation, and where it is off, writing nothing' do
      sign_in ada
      post organisation_membership_handover_request_path(organisation, membership_of(cleo))
      expect(response).to have_http_status(:see_other)
      expect(handover_requests).to eq(1) # the same door writes for an admin and an active member

      # Ben works in a project, so he sees the admins (MembershipPolicy::Scope): his refusal is the
      # policy's, as for the other writes of the page, not the 404 of a membership he cannot see.
      in_org do
        project = create(:project, organisation: organisation)
        create(:project_permission, user: ben, project: project, tickets_access: 'read_write')
      end
      refusals = {
        'a non-admin' => [ben, -> { post organisation_membership_handover_request_path(organisation, membership_of(ada)) }],
        'oneself' => [ada, -> { post organisation_membership_handover_request_path(organisation, membership_of(ada)) }],
        'a deactivated member' => [ada, -> { post organisation_membership_handover_request_path(organisation, membership_of(dirk)) }],
        'another organisation' => [ada, lambda {
          post organisation_membership_handover_request_path(organisation, membership_of(olga, other_organisation))
        }]
      }
      refusals.each do |name, (user, request)|
        sign_in user
        request.call
        if name == 'another organisation'
          expect(response).to have_http_status(:not_found), name
        else
          expect(response).to have_http_status(:found), name
          expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized')), name
        end
        expect(handover_requests).to eq(1), name
      end

      switch_conversations(on: false)
      sign_in ada
      post organisation_membership_handover_request_path(organisation, membership_of(ben))
      expect(response).to have_http_status(:not_found)
      expect(handover_requests).to eq(1)
    end
  end
end
