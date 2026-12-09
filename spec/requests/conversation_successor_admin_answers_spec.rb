# frozen_string_literal: true

require 'rails_helper'

# What:  what an account admin gets from "Nachfolge vorschlagen …": the members
#        page with its menu row, the page of the proposal and the answer of
#        sending it.
# Why:   an admin must not learn whether, where or how often somebody is alone
#        in a conversation. The request only enqueues Conversations::SuccessorProposalJob;
#        so every answer, and the work behind it, is the same for no such
#        conversation and for five.
# How:   requests of signed-in people. Answers are compared after normalising
#        only what differs between two requests in one state (measured first:
#        normalised_headers and #normalised); the statements of a request are
#        counted (spec/support/sql_capture.rb). Every refusal stands beside a
#        request that gets through.
RSpec.describe 'Proposing a successor, as the admin sees it', :ci_guard, :conversations_on, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:other_organisation) { create(:organisation, name: 'Süd GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }

  # The account admin who proposes.
  let!(:ada) { person('Ada', 'Admin', admin_role) }
  # A member who will be alone in conversations.
  let!(:ben) { person('Ben', 'Berg', member_role) }
  # The candidate: an active member whose role takes a seat.
  let!(:cleo) { person('Cleo', 'Clausen', member_role) }
  # A guest: no seat.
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

  # Headers that differ between two answers in one state (measured on the three
  # requests): the id and the run time of the request, the session cookie,
  # written again with every answer, and the etag, a digest of the raw body,
  # which moves with the second the session ends (normalised in the body below,
  # which is compared). Every other header is compared.
  let(:normalised_headers) { %w[x-request-id x-runtime set-cookie etag] }

  around { |example| with_test_queue_adapter { example.run } }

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

  # Five conversations in which Ben reads and is alone: he is their only participant.
  def leave_alone(user, count: 5)
    in_org do
      Array.new(count) do |number|
        create(:conversation, organisation: organisation, creator: user, title: "Rückfrage #{number}").tap do |conversation|
          create(:conversation_participant, conversation: conversation, user: user)
        end
      end
    end
  end

  def alone_titles = in_org { Conversation.where(organisation_id: organisation.id).pluck(:title) }

  # What differs between two answers in one state (measured): the request forgery
  # tokens, the nonces of the scripts and the moment the session ends, which moves
  # with the second of the request. Nothing else is touched.
  def normalised(body)
    body.gsub(/(name="authenticity_token" value=")[^"]+"/, '\1TOKEN"')
        .gsub(/(data-session-timeout-expires-at-value=")[^"]+"/, '\1MOMENT"')
        .gsub(/(name="csrf-token" content=")[^"]+"/, '\1TOKEN"')
        .gsub(/nonce="[^"]+"/, 'nonce="NONCE"')
  end

  # The whole answer of a request, normalised, and the statements it ran.
  def answer_of(&)
    statements = capture_sql(&)
    headers = response.headers.to_h.transform_keys(&:downcase).except(*normalised_headers)
    { status: response.status, headers: headers, body: normalised(response.body), flash: flash.to_h,
      statements: statements.size }
  end

  def members_page = organisation_memberships_path(organisation)
  def proposal_page = new_organisation_conversation_succession_path(organisation)

  def propose(candidate_id)
    post organisation_conversation_succession_path(organisation), params: { conversation_succession: { candidate_id: candidate_id } }
  end

  def proposal_jobs = enqueued_jobs.select { |job| job[:job] == Conversations::SuccessorProposalJob }
  def page = Nokogiri::HTML(response.body)

  describe 'the same answers for no conversation in which somebody is alone and for five' do
    {
      'the members page' => ->(spec) { spec.get spec.members_page },
      'the page of the proposal' => ->(spec) { spec.get spec.proposal_page },
      'sending the proposal' => ->(spec) { spec.propose(spec.cleo.id) }
    }.each do |label, request|
      it "gives #{label} with the same status, headers, body, flash and statements" do
        sign_in ada
        request.call(self) # warms what a first request of a process loads once
        first = answer_of { request.call(self) }
        expect(first[:status]).to be_in([200, 303]), label
        expect(answer_of { request.call(self) }).to eq(first) # two answers in one state

        leave_alone(ben)
        expect(alone_titles.size).to eq(5)
        five = answer_of { request.call(self) }

        expect(five).to eq(first)
        alone_titles.each { |title| expect(response.body).not_to include(title) }
      end
    end

    it 'names no conversation in the page that follows the proposal' do
      leave_alone(ben)
      sign_in ada
      propose(cleo.id)
      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(page.at_css('#members_workspace [role=status]').text.strip).to eq(I18n.t('member_management.succession.proposed'))
      alone_titles.each { |title| expect(response.body).not_to include(title) }
    end
  end

  describe 'sending the proposal' do
    it 'enqueues one job with the organisation, the candidate and the proposer, and answers with the members page' do
      sign_in ada
      propose(cleo.id)

      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{members_page}")
      expect(flash[:notice]).to eq(I18n.t('member_management.succession.proposed'))
      expect(proposal_jobs.map { |job| ActiveJob::Arguments.deserialize(job[:args]) })
        .to eq([[organisation.id, cleo.id, ada.id]])
    end

    it 'takes the admin themselves as the candidate' do
      sign_in ada
      propose(ada.id)

      expect(response).to have_http_status(:see_other)
      expect(proposal_jobs.map { |job| ActiveJob::Arguments.deserialize(job[:args]) })
        .to eq([[organisation.id, ada.id, ada.id]])
    end

    it 'offers only the active members whose role takes a seat' do
      sign_in ada
      get proposal_page

      expect(response).to have_http_status(:ok)
      offered = page.css('select[name="conversation_succession[candidate_id]"] option').filter_map { |option| option['value'].presence }
      expect(offered).to contain_exactly(ada.id, ben.id, cleo.id)
    end

    {
      'a guest' => ->(spec) { spec.gus.id },
      'a deactivated member' => ->(spec) { spec.dirk.id },
      'a member of another organisation' => ->(spec) { spec.olga.id },
      'an id that names nobody' => ->(_spec) { SecureRandom.uuid },
      'no id' => ->(_spec) { '' },
      'a list' => ->(spec) { [spec.cleo.id] }
    }.each do |label, candidate|
      it "draws the form again for #{label} and enqueues nothing, where a valid candidate enqueues" do
        sign_in ada
        propose(cleo.id)
        expect(proposal_jobs.size).to eq(1)
        clear_enqueued_jobs

        propose(candidate.call(self))

        expect(response).to have_http_status(:unprocessable_content)
        expect(page.at_css('[data-conversation-succession-error]').text.strip)
          .to eq(I18n.t('member_management.succession.choose_candidate'))
        expect(proposal_jobs).to be_empty
      end
    end

    it 'refuses a member who is no account admin, page and request, where the admin gets through' do
      sign_in ada
      get proposal_page
      expect(response).to have_http_status(:ok)
      propose(cleo.id)
      expect(proposal_jobs.size).to eq(1)
      clear_enqueued_jobs

      sign_in ben
      get proposal_page
      expect(response).to have_http_status(:found)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
      propose(cleo.id)
      expect(response).to have_http_status(:found)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
      expect(proposal_jobs).to be_empty
    end

    it 'answers 404 where conversations are off, page and request, where they are on it gets through' do
      sign_in ada
      propose(cleo.id)
      expect(proposal_jobs.size).to eq(1)
      clear_enqueued_jobs

      switch_conversations(on: false)
      get proposal_page
      expect(response).to have_http_status(:not_found)
      propose(cleo.id)
      expect(response).to have_http_status(:not_found)
      expect(proposal_jobs).to be_empty
    end

    it 'answers as every page of an organisation the admin is no member of, and enqueues nothing' do
      sign_in ada
      propose(cleo.id)
      expect(proposal_jobs.size).to eq(1)
      clear_enqueued_jobs

      get organisation_memberships_path(other_organisation)
      expected = [response.status, response.location]
      expect(expected.first).to eq(302)

      get new_organisation_conversation_succession_path(other_organisation)
      expect([response.status, response.location]).to eq(expected)
      post organisation_conversation_succession_path(other_organisation),
           params: { conversation_succession: { candidate_id: olga.id } }
      expect([response.status, response.location]).to eq(expected)
      expect(proposal_jobs).to be_empty
    end
  end

  describe 'the row "Nachfolge vorschlagen …" of the members page' do
    def menu_row = page.at_css("[data-members-head-menu] a[href='#{proposal_page}']")

    it 'stands in the head for an account admin, and not for a member or where conversations are off' do
      sign_in ada
      get members_page
      expect(menu_row.text.strip).to eq(I18n.t('member_management.succession.menu'))

      sign_in ben
      get members_page
      expect(response).to have_http_status(:ok)
      expect(page.at_css('#members_workspace')).to be_present
      expect(menu_row).to be_nil

      switch_conversations(on: false)
      sign_in ada
      get members_page
      expect(page.at_css('#members_workspace')).to be_present
      expect(menu_row).to be_nil
    end
  end
end
