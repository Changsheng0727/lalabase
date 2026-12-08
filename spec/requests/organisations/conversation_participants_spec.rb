# frozen_string_literal: true

require 'rails_helper'

# What:  "+ Person" in the head of a conversation: the panel of who takes part,
#        adding a person, removing one (Organisations::ConversationParticipantsController).
# Why:   the participant row is the whole permission to read a conversation.
#        Pinned:
#        * every door is found through the read rule: whoever does not take part
#          gets the 404 of a conversation that does not exist, and nobody is added
#          or removed;
#        * only the people the form of a new conversation would offer can be added
#          (a member without a project sees the account admins, never a
#          member they may not see), and the panel says that the person will read
#          everything written so far;
#        * the creator is never removed, nobody removes themselves, and a
#          removed person reads nothing from then on.
# How:   requests of signed-in people; the people of the conversation counted
#        before and after every refusal.
RSpec.describe 'The participants of a conversation', :ci_guard, :conversations_on, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }
  let(:other_project) { in_org { create(:project, organisation: organisation, name: 'Intern-Okapi') } }

  # An account admin who starts the conversation.
  let(:ada) { person('Ada', 'Autorin', admin_role) }
  # A member of the project, who takes part.
  let(:ben) { person('Ben', 'Leser', member_role, projects: [project]) }
  # A customer without a project, who takes part.
  let(:gus) { person('Gus', 'Kunde', member_role) }
  # A member of another project: neither Ben nor Gus sees her among the members.
  let(:cleo) { person('Cleo', 'Fremd', member_role, projects: [other_project]) }
  # An account admin who does not take part.
  let(:dora) { person('Dora', 'Admin', admin_role) }
  # A member of the project who does not take part: Ben sees him, Gus does not.
  let(:finn) { person('Finn', 'Projekt', member_role, projects: [project]) }

  let(:token) { 'b2' * 16 }
  let!(:conversation) do
    Prosopite.pause do
      [ada, ben, gus, cleo, dora, finn]
      in_org do
        result = Actors::StartConversation.call(
          organisation: organisation, current_user: ada,
          params: { title: 'Budget-Giraffe', body: 'Das Angebot steht.', recipient_ids: [ben.id, gus.id] }
        )
        result.success? ? result.resource : raise(result.errors.to_s)
      end
    end
  end

  before { Prosopite.pause } # the layout's render path repeats reads that are not this page's
  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def person(first_name, last_name, role, projects: [])
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      projects.each do |each_project|
        create(:project_permission, user: user, project: each_project, tickets_access: 'read_write',
                                    notes_access: 'read_write', documents_access: 'read_write')
      end
    end
    user
  end

  def page = Nokogiri::HTML(response.body)
  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html' }
  def opening = "[data-conversation-id='#{conversation.id}'][data-conversation-view='#{token}']"
  def stream_targets = Nokogiri::HTML(response.body).css('turbo-stream').map { |stream| stream['targets'] }
  def people = in_org { ConversationParticipant.where(conversation_id: conversation.id).pluck(:user_id).sort }
  def reads?(user) = in_org { Conversation.visible_to(user).exists?(id: conversation.id) }

  def panel(headers: stream_headers)
    get new_organisation_conversation_participant_path(organisation, conversation, conversation_view: token),
        headers: headers
  end

  def add(user_id, headers: stream_headers)
    post organisation_conversation_participants_path(organisation, conversation),
         params: { participant: { user_id: user_id }, conversation_view: token }, headers: headers
  end

  def remove(user_id, headers: stream_headers)
    delete organisation_conversation_participant_path(organisation, conversation, user_id),
           params: { conversation_view: token }, headers: headers
  end

  def offered = page.css('[data-conversation-candidates] option').filter_map { |option| option['value'].presence }

  def doors
    {
      'the panel' => -> { panel },
      'adding' => -> { add(dora.id) },
      'removing' => -> { remove(gus.id) }
    }
  end

  describe 'every door' do
    it 'answers 404 to whoever does not take part, whatever right they hold, and changes nobody' do
      before_people = people
      [dora, finn].each do |outsider|
        doors.each do |door, request|
          sign_in outsider
          request.call
          expect(response).to have_http_status(:not_found), "#{door} answered #{response.status} for #{outsider.first_name}"
        end
      end
      expect(people).to eq(before_people)
    end

    it 'answers 404 at every door while conversations are switched off' do
      switch_conversations(on: false)
      before_people = people
      doors.each do |door, request|
        sign_in ben
        request.call
        expect(response).to have_http_status(:not_found), "#{door} answered #{response.status}"
      end
      expect(people).to eq(before_people)
    end

    it 'leads a participant who was deactivated to the organisation picker at every door, and changes nobody' do
      in_org { Membership.find_by(user: ben).update!(active: false) }
      before_people = people
      doors.each do |door, request|
        sign_in ben
        request.call
        expect(response).to redirect_to(select_organisation_path), "#{door} answered #{response.status}"
      end
      expect(people).to eq(before_people)
    end
  end

  describe 'the panel' do
    it 'draws into the opening that asked, and lists who takes part' do
      sign_in ben
      panel

      expect(response).to have_http_status(:ok)
      expect(stream_targets).to include("#{opening} #conversation_people_panel")
      names = page.css('[data-conversation-participant]').map { |entry| entry.at_css('[data-participant-name]').text.strip }
      expect(names).to contain_exactly('Ada Autorin', 'Ben Leser', 'Gus Kunde')
    end

    it 'offers removing everybody but the creator and oneself' do
      sign_in ben
      panel

      removable = page.css('[data-conversation-participant]').select { |entry| entry.at_css('[data-participant-remove]') }
      expect(removable.map { |entry| entry['data-conversation-participant'] }).to eq([gus.id])
    end

    it 'offers whom the form of a new conversation offers, without who takes part' do
      sign_in gus
      panel
      expect(offered).to eq([dora.id])

      sign_in ben
      panel
      expect(offered).to contain_exactly(dora.id, finn.id)
      expect(response.body).not_to include('Cleo')
    end

    it 'says that the person will read everything written so far' do
      sign_in ben
      panel

      expect(page.at_css('[data-conversation-history-warning]').text).to include('alles')
    end

    it 'is a page of its own for a request without a script' do
      sign_in ben
      panel(headers: {})

      expect(response).to have_http_status(:ok)
      expect(page.at_css('[data-conversation-participants-page]')).to be_present
      expect(offered).to contain_exactly(dora.id, finn.id)
    end

    # With a script the forms of that page are sent by Turbo, and the answer
    # is a stream into the opening that sent them. The page is such an
    # opening, so a change shows there; "Schließen" leads back to the
    # conversation.
    it 'is an opening of its own, which the answers of its forms are drawn into' do
      sign_in ben
      panel(headers: {})
      expect(page.at_css("#{opening} #conversation_people_panel [data-conversation-candidates]")).to be_present
      close = page.css('[data-conversation-people-panel] a').find { |link| link.text.strip == 'Schließen' }
      expect(close&.[]('href')).to eq(organisation_conversation_path(organisation, conversation))

      add(dora.id)
      expect(stream_targets).to include("#{opening} #conversation_people_panel")
    end
  end

  describe 'adding' do
    it 'adds an offered person, who reads the conversation from then on, and draws the head again' do
      sign_in gus
      add(dora.id)

      expect(response).to have_http_status(:ok)
      expect(people).to include(dora.id)
      expect(reads?(dora)).to be(true)
      expect(response.headers['X-Conversation-Changed']).to eq('1')
      expect(stream_targets).to include("#{opening} #conversation_details", "#{opening} #conversation_people_panel")
      expect(response.body).to include('Dora Admin')
    end

    it 'refuses whom the person is not offered with the answer of nobody, and adds nobody' do
      sign_in gus
      answers = [cleo.id, finn.id, SecureRandom.uuid, 'niemand', ada.id].map do |id|
        add(id)
        [response.status, page.at_css('[data-conversation-participants-error]')&.text&.strip]
      end

      expect(answers.first(4).uniq.size).to eq(1)
      expect(answers.first.first).to eq(422)
      expect(answers.last.first).to eq(422) # already takes part
      expect(people).to eq([ada.id, ben.id, gus.id].sort)
    end

    it 'answers 400 to a choice that is no form, and adds nobody' do
      ['niemand', [dora.id]].each do |choice|
        sign_in gus # the page of an error signs the session out
        post organisation_conversation_participants_path(organisation, conversation),
             params: { participant: choice, conversation_view: token }, headers: stream_headers
        expect(response).to have_http_status(:bad_request), "#{choice.inspect} answered #{response.status}"
      end
      expect(people).to eq([ada.id, ben.id, gus.id].sort)
    end
  end

  describe 'removing' do
    it 'removes a person, who gets the 404 of a conversation that does not exist from then on' do
      sign_in ben
      remove(gus.id)

      expect(response).to have_http_status(:ok)
      expect(people).not_to include(gus.id)
      expect(response.headers['X-Conversation-Changed']).to eq('1')
      expect(stream_targets).to include("#{opening} #conversation_details")

      sign_in gus
      get organisation_conversation_path(organisation, conversation)
      expect(response).to have_http_status(:not_found)
    end

    it 'never removes the creator, and nobody removes themselves' do
      sign_in ben
      remove(ada.id)
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('[data-conversation-participants-error]')).to be_present

      remove(ben.id)
      expect(response).to have_http_status(:unprocessable_content)
      expect(people).to eq([ada.id, ben.id, gus.id].sort)
    end

    it 'answers 404 for a person who does not take part, and for an id that names nobody' do
      [dora.id, SecureRandom.uuid, 'niemand'].each do |id|
        sign_in ben # an error page signs the test session out
        remove(id)
        expect(response).to have_http_status(:not_found), "#{id} answered #{response.status}"
      end
      expect(people).to eq([ada.id, ben.id, gus.id].sort)
    end
  end

  # BaseActor answers an unexpected error with :internal_error in production
  # instead of raising it: a 500, never its text at the panel.
  describe 'an unexpected failure of a writer' do
    let(:failure) do
      Actors::BaseActor::Result.new(success: false, errors: ['PG::ConnectionBad: geheim'], code: :internal_error)
    end

    it 'answers 500 to adding and removing, without its text' do
      allow(Actors::AddConversationParticipant).to receive(:call).and_return(failure)
      allow(Actors::RemoveConversationParticipant).to receive(:call).and_return(failure)
      { 'adding' => -> { add(finn.id) }, 'removing' => -> { remove(gus.id) } }.each do |door, request|
        sign_in ben
        request.call
        expect(response).to have_http_status(:internal_server_error), "#{door} answered #{response.status}"
        expect(response.body).not_to include('geheim')
      end
    end
  end
end
