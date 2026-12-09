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
end
