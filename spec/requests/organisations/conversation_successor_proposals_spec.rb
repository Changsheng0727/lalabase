# frozen_string_literal: true

require 'rails_helper'

# What:  a successor an account admin proposed, as the person alone in a
#        conversation meets it: the row "Vorschlag" in the notice above the reply
#        field, and "Zustimmen" and "Ablehnen"
#        (Organisations::ConversationSuccessorProposalsController,
#        Actors::DecideConversationSuccessor).
# Why:   the decision belongs to the person left alone. The row stands only while
#        that person is alone and the proposal is valid; whoever does not read the
#        conversation (an account admin, the proposer) gets the 404 of a
#        conversation that does not exist.
# How:   requests of signed-in people at desk and phone width and in the lane of
#        the list above the organisations; every refusal stands beside a request
#        that gets through.
RSpec.describe 'A successor proposed for a conversation', :ci_guard, :conversations_on, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:second_organisation) { create(:organisation, name: 'Süd GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  # Ada and Ben see each other through it, so Ada may write to Ben.
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }

  # Proposes; an account admin who does not take part.
  let!(:paula) { person('Paula', 'Admin', admin_role) }
  # Alone in the conversation once Ben reads no more.
  let!(:ada) { person('Ada', 'Autorin', member_role, projects: [project]) }
  let!(:ben) { person('Ben', 'Leser', member_role, projects: [project]) }
  # The candidate.
  let!(:cleo) { person('Cleo', 'Clausen', member_role) }
  # Another account admin and a member, neither takes part.
  let!(:dora) { person('Dora', 'Admin', admin_role) }
  let!(:olaf) { person('Olaf', 'Ohne', member_role) }

  let(:first_text) { 'Vertraulich-Okapi: das Angebot steht.' }
  let!(:conversation) do
    Prosopite.pause do
      in_org do
        result = Actors::StartConversation.call(
          organisation: organisation, current_user: ada,
          params: { title: 'Budget-Giraffe', body: first_text, recipient_ids: [ben.id] }
        )
        result.success? ? result.resource : raise(result.errors.to_s)
      end
    end
  end

  before do
    Prosopite.pause # the layout's render path repeats reads that are not this page's
    deactivate(ben)
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role, projects: [])
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      projects.each { |each| create(:project_permission, user: user, project: each, tickets_access: 'read_write') }
    end
    user
  end

  def membership_of(user) = Membership.find_by!(user_id: user.id, organisation_id: organisation.id)
  def deactivate(user) = membership_of(user).update_columns(active: false)
  def reactivate(user) = membership_of(user).update_columns(active: true)

  def propose(candidate: cleo, proposer: paula, target: conversation)
    in_org do
      ConversationSuccessorProposal.where(conversation_id: target.id).undecided.delete_all
      ConversationSuccessorProposal.create!(conversation: Conversation.find(target.id), candidate: candidate,
                                            proposed_by: proposer)
    end
  end

  def proposal_state(proposal)
    in_org { ConversationSuccessorProposal.find(proposal.id).slice(:decision, :decided_by_id).values }
  end

  def posts = in_org { ConversationPost.where(conversation_id: conversation.id).in_order.to_a }
  def name_of(user) = user.display_name(mode: User::PreferenceStore::NAME_DISPLAY_DEFAULT)

  def page = Nokogiri::HTML(response.body)
  def show_path(**query) = organisation_conversation_path(organisation, conversation, **query)
  def notice(doc = page) = doc.at_css("turbo-frame#alone_conversation_#{conversation.id}")
  def proposal_row(doc = page) = notice(doc)&.at_css('[data-conversation-successor-proposal]')
  def view_token = page.at_css("[data-conversation-id='#{conversation.id}'][data-conversation-view]")['data-conversation-view']
  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html' }

  def sentence(proposer: paula, candidate: cleo)
    I18n.t('views.organisations.conversations.alone.successor.proposed',
           proposer: name_of(proposer), candidate: name_of(candidate), first_name: candidate.first_name)
  end

  # The row as drawn: its proposal, its sentence, and where its two buttons send.
  def drawn(doc = page)
    row = proposal_row(doc)
    return nil unless row

    forms = row.css('form').index_by { |form| form.at_css('button')['data-conversation-successor-decision'] }
    { id: row['data-conversation-successor-proposal'],
      mark: row.css('span').first.text.strip,
      sentence: row.css('span')[1].text.strip,
      buttons: forms.transform_values { |form| [form['action'], form.at_css('button').text.strip] } }
  end

  def expected_row(proposal, line = sentence)
    { id: proposal.id, mark: I18n.t('views.organisations.conversations.alone.successor.mark'), sentence: line,
      buttons: {
        'accept' => [accept_organisation_conversation_successor_proposal_path(organisation, conversation, proposal),
                     I18n.t('views.organisations.conversations.alone.successor.accept')],
        'decline' => [decline_organisation_conversation_successor_proposal_path(organisation, conversation, proposal),
                      I18n.t('views.organisations.conversations.alone.successor.decline')]
      } }
  end

  # Opens the conversation as `user` and sends a decision from that opening.
  def decide(decision, proposal, as: ada, headers: stream_headers)
    sign_in as
    get show_path
    token = response.ok? ? view_token : SecureRandom.hex(16)
    patch public_send(:"#{decision}_organisation_conversation_successor_proposal_path", organisation, conversation, proposal),
          params: { conversation_view: token }, headers: headers
    token
  end

  # The notice the answer of a decision draws into its opening.
  def answered_notice(token)
    stream = Nokogiri::HTML5.fragment(response.body).css('turbo-stream').find do |each|
      each['targets'] == "[data-conversation-id='#{conversation.id}'][data-conversation-view='#{token}'] #alone_conversation_#{conversation.id}"
    end
    Nokogiri::HTML5.fragment(stream.at_css('template').inner_html)
  end

  describe 'the row "Vorschlag"' do
    { 'desk' => {}, 'phone' => { viewport: 'mobile' } }.each do |width, query|
      it "stands in the notice at #{width} width, with the sentence, the mark and both decisions" do
        sign_in ada
        get show_path(**query)
        expect(notice['data-alone-state']).to eq('alone')
        expect(proposal_row).to be_nil

        proposal = propose
        get show_path(**query)

        expect(response).to have_http_status(:ok)
        expect(drawn).to eq(expected_row(proposal))
        expect(proposal_row.css('form input[name="conversation_view"]').map { |input| input['value'] }.uniq).to eq([view_token])
        expect(proposal_row.css('form').map { |form| form['data-turbo-frame'] }.uniq).to eq(['_top'])
      end
    end

    it 'stands in the lane of the list above the organisations' do
      in_org(second_organisation) do
        create(:membership, user: ada, organisation: second_organisation, role: create(:role, organisation: second_organisation),
                            active: true)
      end
      proposal = propose
      sign_in ada
      get all_conversations_path(conversation: conversation.id), headers: { 'Turbo-Frame' => 'ticket_pane' }
      expect(response).to have_http_status(:ok)
      source = page.at_css('turbo-frame#ticket_pane turbo-frame#ticket_display_frame')['src']
      expect(source).to eq(show_path(frame: 'content', frame_id: 'ticket_display_frame'))

      get source, headers: { 'Turbo-Frame' => 'ticket_display_frame' }

      expect(response).to have_http_status(:ok)
      expect(drawn).to eq(expected_row(proposal))
    end

    it 'words a proposal of the admin themselves as their wish to join' do
      proposal = propose(candidate: paula, proposer: paula)
      sign_in ada
      get show_path

      line = I18n.t('views.organisations.conversations.alone.successor.self_proposed', proposer: name_of(paula))
      expect(drawn).to eq(expected_row(proposal, line))
    end

    it 'spells the names as the reader reads names' do
      ada.update!(preferences: { 'name_display' => 'initial_last' })
      propose
      sign_in ada
      get show_path

      expect(drawn[:sentence]).to eq(
        I18n.t('views.organisations.conversations.alone.successor.proposed',
               proposer: paula.display_name(mode: 'initial_last'), candidate: cleo.display_name(mode: 'initial_last'),
               first_name: 'Cleo')
      )
    end

    it 'is not drawn while somebody else reads, and is again once nobody does' do
      proposal = propose
      reactivate(ben)
      sign_in ada
      get show_path
      expect(notice['data-alone-state']).to eq('open')
      expect(proposal_row).to be_nil

      deactivate(ben)
      get show_path
      expect(drawn).to eq(expected_row(proposal))
    end

    it 'is not drawn while an invitation runs there' do
      proposal = propose
      sign_in ada
      get show_path
      expect(drawn).to eq(expected_row(proposal))

      in_org do
        invitation = create(:invitation, organisation: organisation, email: 'neu@example.com', sent_at: 1.hour.ago,
                                         conversation_only: true, inviter: ada)
        create(:conversation_invitation, conversation: Conversation.find(conversation.id), invitation: invitation,
                                         sent_at: 1.hour.ago, added_by: ada)
      end
      get show_path
      expect(notice['data-alone-state']).to eq('open')
      expect(proposal_row).to be_nil
    end

    {
      'a deactivated candidate' => ->(spec) { spec.deactivate(spec.cleo) },
      'a candidate whose role takes no seat any more' => lambda { |spec|
        spec.in_org { spec.membership_of(spec.cleo).update!(role: Role.guest_for(spec.organisation)) }
      },
      'a deactivated proposer' => ->(spec) { spec.deactivate(spec.paula) }
    }.each do |label, change|
      it "is not drawn for #{label}" do
        proposal = propose
        sign_in ada
        get show_path
        expect(drawn).to eq(expected_row(proposal))

        change.call(self)
        get show_path

        expect(notice['data-alone-state']).to eq('alone')
        expect(notice.at_css('[data-conversation-alone]')).to be_present
        expect(proposal_row).to be_nil
      end
    end

    it 'is not drawn for a proposal that was decided' do
      proposal = propose
      sign_in ada
      get show_path
      expect(drawn).to eq(expected_row(proposal))

      in_org { ConversationSuccessorProposal.where(id: proposal.id).update_all(decision: 'declined') }
      get show_path
      expect(proposal_row).to be_nil
    end
  end

  describe 'agreeing' do
    it 'lets the candidate in with an entry, the read mark at it and one live signal, and they read the whole history' do
      proposal = propose
      before_count = posts.size
      token = decide(:accept, proposal)

      expect(response).to have_http_status(:ok)
      expect(response.headers[ConversationHead::CHANGED_HEADER]).to eq('1')
      entry = posts.last
      expect(posts.size).to eq(before_count + 1)
      expect(entry.attributes.slice('kind', 'system_event', 'user_id', 'subject_user_id', 'second_user_id', 'origin'))
        .to eq('kind' => 'system', 'system_event' => 'successor_joined', 'user_id' => ada.id, 'subject_user_id' => cleo.id,
               'second_user_id' => paula.id, 'origin' => 'web')
      row = in_org { ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: cleo.id) }
      expect([row.added_by_id, row.last_read_position]).to eq([ada.id, entry.position])
      expect(proposal_state(proposal)).to eq(['accepted', ada.id])
      expect(Conversations::LiveSignal).to have_received(:call).once
                                                               .with(conversation_id: conversation.id, position: entry.position, organisation: organisation)
      expect(answered_notice(token).at_css('turbo-frame')['data-alone-state']).to eq('open')

      sign_in cleo
      get show_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(first_text)
      expect(page.text).to include(
        I18n.t('views.organisations.conversations.show.system_entries.successor_joined',
               name: name_of(cleo), proposer: name_of(paula), actor: name_of(ada))
      )
    end

    { de: 'Cleo Clausen ist dabei · vorgeschlagen von Paula Admin, zugestimmt von Ada Autorin',
      en: 'Cleo Clausen joined · proposed by Paula Admin, agreed by Ada Autorin' }.each do |locale, line|
      it "names the entry in #{locale}" do
        decide(:accept, propose)

        sign_in ada
        get show_path(locale: locale)
        expect(page.css('#conversation_posts p.text-xs').map { |node| node.text.squish }).to include(line)
      end
    end

    it 'leads back to the conversation without a script' do
      proposal = propose
      decide(:accept, proposal, headers: {})

      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{show_path}")
      expect(proposal_state(proposal)).to eq(['accepted', ada.id])
    end
  end

  describe 'declining' do
    it 'marks the proposal declined and writes no entry, no signal and no row of the inbox' do
      proposal = propose
      before = [posts.size, in_org { Notification.count }]
      token = decide(:decline, proposal)

      expect(response).to have_http_status(:ok)
      expect(proposal_state(proposal)).to eq(['declined', ada.id])
      expect([posts.size, in_org { Notification.count }]).to eq(before)
      expect(Conversations::LiveSignal).not_to have_received(:call)
      expect(in_org { ConversationParticipant.exists?(conversation_id: conversation.id, user_id: cleo.id) }).to be(false)
      notice_now = answered_notice(token).at_css('turbo-frame')
      expect(notice_now['data-alone-state']).to eq('alone')
      expect(notice_now.at_css('[data-conversation-successor-proposal]')).to be_nil
    end

    it 'keeps the job from proposing the declined candidate there again' do
      decide(:decline, propose)

      ActsAsTenant.current_tenant = nil
      Conversations::SuccessorProposalJob.perform_now(organisation.id, cleo.id, paula.id)

      expect(in_org { ConversationSuccessorProposal.where(conversation_id: conversation.id).pluck(:decision) }).to eq(['declined'])
    end
  end

  describe 'a decision that is refused, answered with the notice as it stands' do
    def refused(token, code)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.headers[ConversationHead::CHANGED_HEADER]).to be_nil
      found = answered_notice(token)
      expect(found.at_css('[data-conversation-successor-error]').text.strip).to eq(I18n.t("services.actors.conversations.#{code}"))
      found.at_css('turbo-frame')
    end

    it 'once somebody else reads again, beside a decision that gets through' do
      proposal = propose
      sign_in ada
      get show_path
      expect(drawn).to eq(expected_row(proposal))

      reactivate(ben)
      token = decide(:accept, proposal)

      expect(refused(token, :not_alone)['data-alone-state']).to eq('open')
      expect(proposal_state(proposal)).to eq([nil, nil])
      expect(Conversations::LiveSignal).not_to have_received(:call)
    end

    it 'without a script, with the reason on the conversation it leads back to' do
      proposal = propose
      reactivate(ben)
      decide(:accept, proposal, headers: {})

      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{show_path}")
      expect(proposal_state(proposal)).to eq([nil, nil])
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(page.text).to include(I18n.t('services.actors.conversations.not_alone'))
    end

    it 'for a proposal that was replaced, and decides the one that replaced it' do
      replaced = propose
      newer = propose(candidate: dora)

      token = decide(:accept, replaced)
      frame = refused(token, :proposal_gone)
      expect(frame.at_css('[data-conversation-successor-proposal]')['data-conversation-successor-proposal']).to eq(newer.id)

      decide(:decline, newer)
      expect(response).to have_http_status(:ok)
      expect(proposal_state(newer)).to eq(['declined', ada.id])
    end

    it 'for a proposal that is not valid any more' do
      proposal = propose
      deactivate(cleo)

      token = decide(:accept, proposal)

      expect(refused(token, :proposal_gone)['data-alone-state']).to eq('alone')
      expect(proposal_state(proposal)).to eq([nil, nil])
    end

    it 'never because of the mark: a conversation whose mark is set is decided as without it' do
      proposal = propose
      in_org { Conversation.where(id: conversation.id).update_all(frozen_at: Time.current) }

      token = decide(:accept, proposal)

      expect(response).to have_http_status(:ok)
      expect(proposal_state(proposal)).to eq(['accepted', ada.id])
      expect(answered_notice(token).at_css('turbo-frame')['data-alone-state']).to eq('open')
    end

    it 'for a candidate who takes part already' do
      proposal = propose(candidate: ada)

      token = decide(:accept, proposal)

      refused(token, :already_participant)
      expect(proposal_state(proposal)).to eq([nil, nil])
      expect(posts.map(&:system_event)).not_to include('successor_joined')
    end
  end

  describe 'whoever does not read the conversation' do
    {
      'a member who does not take part' => :olaf,
      'an account admin who does not take part' => :dora,
      'the proposer' => :paula
    }.each do |label, name|
      it "gets the 404 for #{label}, never a 403, beside the reader who gets the row" do
        proposal = propose
        sign_in ada
        get show_path
        expect(drawn).to eq(expected_row(proposal))

        stranger = public_send(name)
        sign_in stranger
        get show_path
        expect(response).to have_http_status(:not_found)
        sign_in stranger # a raised 404 drops the test's sign-in
        %i[accept decline].each do |decision|
          patch public_send(:"#{decision}_organisation_conversation_successor_proposal_path", organisation, conversation, proposal),
                params: { conversation_view: SecureRandom.hex(16) }, headers: stream_headers
          expect(response).to have_http_status(:not_found), "#{label} #{decision}"
          sign_in stranger # a raised 404 drops the test's sign-in
        end
        expect(proposal_state(proposal)).to eq([nil, nil])
      end
    end

    it 'answers 404 where conversations are off' do
      proposal = propose
      switch_conversations(on: false)
      sign_in ada
      patch accept_organisation_conversation_successor_proposal_path(organisation, conversation, proposal),
            params: { conversation_view: SecureRandom.hex(16) }, headers: stream_headers

      expect(response).to have_http_status(:not_found)
      expect(proposal_state(proposal)).to eq([nil, nil])
    end
  end

  describe 'the entry' do
    it 'is one of the entries after which the people are not the ones a page drew, and of no other list' do
      expect(Conversations::Timeline::AUDIENCE_EVENTS).to include('successor_joined')
      expect(Conversations::Timeline::PEOPLE_EVENTS).not_to include('successor_joined')
      expect(Conversations::Timeline::LEAVING_EVENTS).not_to include('successor_joined')
    end

    it 'goes out over a token as a system entry in the shape of every post' do
      decide(:accept, propose)
      pat = build(:personal_access_token, user: cleo, organisations: [organisation], read_only: true).tap do |token|
        token.token_hash = nil
        token.token_prefix = nil
        token.generate_token!
      end

      get "/api/v1/conversations/#{conversation.id}/posts", headers: { 'Authorization' => "Bearer #{pat.token}" }

      expect(response).to have_http_status(:ok)
      items = response.parsed_body['data']
      entry = items.find { |item| item['system_event'] == 'successor_joined' }
      message = items.find { |item| item['kind'] == 'message' }
      expect(entry.keys).to eq(message.keys)
      expect(entry).to include('kind' => 'system', 'text' => nil, 'origin' => 'web')
      expect(entry['author']['id']).to eq(ada.id)
    end
  end
end
