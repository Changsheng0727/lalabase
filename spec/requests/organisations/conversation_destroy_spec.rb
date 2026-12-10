# frozen_string_literal: true

require 'rails_helper'

# What:  deleting a conversation from the "···" of its head
#        (DELETE /org/:organisation_id/conversations/:id, Actors::DestroyConversation).
# Why:   a delete takes the conversation from everybody in it, so who may send it
#        and what everybody else is answered are pinned here:
#        * the item is drawn only where ConversationPolicy#destroy? says yes, as the
#          last row of the menu, red, below a line, with a question first, as a form
#          of its own that leaves every frame; on the desk, on a phone, in the lane of
#          the list and in the lane above the organisations, in German and English;
#        * the creator deletes; once the creator is no active member, every reader;
#        * the answer is the list the page belongs to, with a line that says so;
#        * everybody else gets the 404 of an id that names nothing, never a 403, and
#          nothing changes;
#        * afterwards no door finds the conversation, and no token inbox lists a row
#          about it.
# How:   requests of signed-in people; each refusal beside the creator's delete in
#        the same state, each place of the item beside a reader it is not drawn for.
RSpec.describe 'Deleting a conversation', :ci_guard, :conversations_on, type: :request do
  include_context 'with conversations over a token'

  let(:member_role) { in_org(north) { create(:role, organisation: north) } }
  # A member of the organisation who takes no part.
  let(:finn) do
    create(:user, first_name: 'Finn', last_name: 'Fuchs').tap do |user|
      in_org(north) { create(:membership, user: user, organisation: north, role: member_role, active: true) }
    end
  end
  # Ada (an account admin) starts it with Lea (a member); Ben is an account admin
  # who takes no part.
  let(:conversation) { start_conversation(north, from: author, to: [reader], title: 'Budget-Giraffe', body: 'Das Angebot steht.') }
  let(:view) { 'd4' * 16 }

  before do
    Prosopite.pause # the layout's render path repeats reads that are not this spec's
    finn
    conversation
    write(conversation, from: reader, body: 'Danke, ich lese mit.')
  end

  after { Prosopite.resume }

  def page = Nokogiri::HTML(response.body)
  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html' }
  def lane_headers = { 'Turbo-Frame' => 'ticket_display_frame' }
  def above(**query) = { 'Referer' => "http://www.example.com#{all_conversations_path(**query)}" }
  def gone? = !in_org(north) { Conversation.exists?(conversation.id) }

  # What a delete would take, counted for this conversation.
  def stored(of = conversation)
    in_org(of.organisation) do
      [Conversation.where(id: of.id).count,
       ConversationPost.where(conversation_id: of.id).count,
       ConversationParticipant.where(conversation_id: of.id).count,
       Notification.where(notifiable_type: 'Conversation', notifiable_id: of.id).count]
    end
  end

  def as(person, language: 'de')
    User.where(id: person.id).update_all(language_preference: language)
    sign_in User.find(person.id)
  end

  def remove!(conversation)
    delete organisation_conversation_path(conversation.organisation, conversation)
  end

  # The item of the "···", or nil: the form that sends DELETE to the conversation.
  def delete_item(of = conversation)
    page.css("form[action='#{organisation_conversation_path(of.organisation, of)}']").find { |form| deletes?(form) }
  end

  def deletes?(form) = form.at_css("input[name='_method'][value='delete']").present?

  # The forms to the conversation's address in the templates of a stream answer.
  def streamed_forms
    page.css('turbo-stream template').map { |template| Nokogiri::HTML(template.inner_html) }
        .flat_map { |part| part.css("form[action='#{organisation_conversation_path(north, conversation)}']") }
  end

  # The places that draw the head of the conversation, each a request.
  def places
    {
      'the page on the desk' => -> { get organisation_conversation_path(north, conversation) },
      'the page on a phone' => -> { get organisation_conversation_path(north, conversation, viewport: 'mobile') },
      'the lane of the list' => lambda {
        get organisation_conversation_path(north, conversation, frame: 'content', frame_id: 'ticket_display_frame'), headers: lane_headers
      },
      'the lane above the organisations' => lambda {
        get organisation_conversation_path(north, conversation, frame: 'content', frame_id: 'ticket_display_frame'),
            headers: lane_headers.merge(above(conversation: conversation.id))
      }
    }
  end

  def expect_the_item(place, language)
    item = delete_item
    expect(item).to be_present, "#{place} drew no delete item in #{language}"
    button = item.at_css('button')
    expect(button.text.strip).to eq(I18n.t('views.organisations.conversations.head.delete', locale: language))
    expect(button['class'].split).to include('more-menu__danger')
    expect(item['data-turbo-confirm']).to eq(I18n.t('views.confirm.delete_conversation', locale: language))
    expect(item['data-turbo-frame']).to eq('_top')
    expect(item.ancestors('form')).to be_empty, "#{place} put the item inside another form"
    menu = item.parent
    expect(menu['class'].split).to include('more-menu__items')
    expect(menu.ancestors('#conversation_menu')).to be_present
    expect(menu.element_children.last).to eq(item), "#{place} drew the item before another row"
    expect(item.previous_element['class'].to_s.split).to include('more-menu__divider')
  end

  describe 'the item' do
    it 'is the last row of the "···", red, below a line, asked first, leaving every frame, wherever the head is drawn, in German and English' do
      %w[de en].each do |language|
        places.each do |place, request|
          as(author, language: language)
          request.call
          expect(response).to have_http_status(:ok), "#{place} answered #{response.status}"
          expect_the_item(place, language)
        end
      end
    end

    it 'is not drawn for a reader who may not delete, at any of those places, beside the creator' do
      places.each do |place, request|
        as(reader)
        request.call
        expect(response).to have_http_status(:ok)
        expect(delete_item).to be_nil, "#{place} drew the delete item for a reader who may not delete"
        expect(page.at_css('#conversation_menu .more-menu__divider')).to be_nil

        as(author)
        request.call
        expect(delete_item).to be_present
      end
    end

    it 'is offered to the other reader by the next answer that draws the head, once the creator is deactivated' do
      as(reader)
      patch mute_organisation_conversation_path(north, conversation), params: { conversation_view: view }, headers: stream_headers
      expect(response).to have_http_status(:ok)
      # The answer draws the head (its form of the title has the same address), without the item.
      expect(streamed_forms).to be_present
      expect(streamed_forms.select { |form| deletes?(form) }).to be_empty

      deactivate!(north, author)
      patch unmute_organisation_conversation_path(north, conversation), params: { conversation_view: view }, headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(streamed_forms.select { |form| deletes?(form) }).to be_present
    end
  end

  describe 'the delete' do
    it 'answers the creator with the list of the organisation and the line that says so, and the conversation is gone' do
      as(author)
      remove!(conversation)

      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{organisation_conversations_path(north)}")
      expect(flash[:notice]).to eq('Unterhaltung gelöscht.')
      expect(stored).to eq([0, 0, 0, 0])

      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(page.at_css('#flash').text).to include('Unterhaltung gelöscht.')
      expect(page.css('[data-conversation-row]')).to be_empty
    end

    it 'says so in English to a creator who reads English' do
      as(author, language: 'en')
      remove!(conversation)

      expect(flash[:notice]).to eq('Conversation deleted.')
    end

    it 'leads from the lane above the organisations to that list, narrowed as it was' do
      as(author)
      delete organisation_conversation_path(north, conversation), headers: above(org: north.id, conversation: conversation.id)

      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{all_conversations_path(org: north.id)}")
      expect(gone?).to be(true)

      other = start_conversation(north, from: author, to: [reader], title: 'Zweite Unterhaltung')
      delete organisation_conversation_path(north, other), headers: above(conversation: other.id)
      expect(response.location).to eq("http://www.example.com#{all_conversations_path}")
    end

    it 'leads from the archive and from the handover list to the plain list' do
      as(author)
      delete organisation_conversation_path(north, conversation),
             headers: { 'Referer' => "http://www.example.com#{organisation_conversations_path(north, archived: '1', conversation: conversation.id)}" }
      expect(response.location).to eq("http://www.example.com#{organisation_conversations_path(north)}")

      other = start_conversation(north, from: author, to: [reader], title: 'Zweite Unterhaltung')
      delete organisation_conversation_path(north, other),
             headers: { 'Referer' => "http://www.example.com#{organisation_conversations_path(north, handover: '1', conversation: other.id)}" }
      expect(response.location).to eq("http://www.example.com#{organisation_conversations_path(north)}")
      expect(stored(other).first).to eq(0)
    end

    it 'lets every reader delete once the creator is no active member, a reader who may not delete before that gets the 404' do
      before_state = stored
      as(reader)
      remove!(conversation)
      expect(response).to have_http_status(:not_found)
      expect(stored).to eq(before_state)

      deactivate!(north, author)
      as(reader)
      remove!(conversation)
      expect(response).to have_http_status(:see_other)
      expect(gone?).to be(true)
    end

    # BaseActor answers an unexpected error with :internal_error in production
    # instead of raising it. That is our failure, not a refusal: no 404, no list
    # and no line that says it was deleted, and the text of the error stays in
    # the log.
    it 'answers an unexpected failure with a 500 without its text, and nothing is gone' do
      failure = Actors::BaseActor::Result.new(success: false, errors: ['PG::ConnectionBad: geheim'], code: :internal_error)
      allow(Actors::DestroyConversation).to receive(:call).and_return(failure)
      before_state = stored
      as(author)
      remove!(conversation)

      expect(response).to have_http_status(:internal_server_error)
      expect(response.location).to be_nil
      expect(flash[:notice]).to be_nil
      expect(response.body).not_to include('geheim')
      expect(stored).to eq(before_state)
    end
  end

  # Each refusal is the answer of an id that names nothing, never a 403, and the
  # creator's delete in the same state goes through (or is refused alike, where
  # nobody may).
  describe 'whoever may not delete' do
    def answer_for(person, path)
      as(person)
      delete path
      [response.status, response.location]
    end

    def nothing_path = organisation_conversation_path(north, SecureRandom.uuid)

    it 'gives somebody who takes no part and an account admin who takes no part the answer of an id that names nothing' do
      before_state = stored
      [finn, third].each do |outsider|
        expect(answer_for(outsider, organisation_conversation_path(north, conversation)))
          .to eq(answer_for(outsider, nothing_path))
        expect(response).to have_http_status(:not_found)
      end
      expect(stored).to eq(before_state)

      expect(answer_for(author, organisation_conversation_path(north, conversation)).first).to eq(303)
    end

    it 'answers the id of another organisation\'s conversation like an id that names nothing, also for its creator' do
      foreign = start_conversation(south, from: author, to: [reader], title: 'Süd-Okapi')
      before_state = stored(foreign)

      expect(answer_for(author, organisation_conversation_path(north, foreign)))
        .to eq(answer_for(author, nothing_path))
      expect(response).to have_http_status(:not_found)
      expect(stored(foreign)).to eq(before_state)

      expect(answer_for(author, organisation_conversation_path(south, foreign)).first).to eq(303)
      expect(stored(foreign).first).to eq(0)
    end

    it 'answers a malformed id like an id that names nothing' do
      expect(answer_for(author, organisation_conversation_path(north, 'kein-schluessel')))
        .to eq(answer_for(author, nothing_path))
      expect(response).to have_http_status(:not_found)

      expect(answer_for(author, organisation_conversation_path(north, conversation)).first).to eq(303)
    end

    it 'answers everybody with the 404 while conversations are off, the creator too, and changes nothing' do
      switch_conversations(on: false)
      north.update_columns(conversations_enabled: false)
      before_state = stored
      [author, reader].each do |person|
        expect(answer_for(person, organisation_conversation_path(north, conversation)))
          .to eq(answer_for(person, nothing_path))
        expect(response).to have_http_status(:not_found)
      end
      expect(stored).to eq(before_state)

      north.update_columns(conversations_enabled: true)
      switch_conversations(on: true)
      expect(answer_for(author, organisation_conversation_path(north, conversation)).first).to eq(303)
    end

    # The route asks the switch by itself: with the second door (ConversationsSwitch)
    # held open, the address of an organisation that is off still names no route.
    it 'closes the route of the delete by itself while conversations are off, without the second door' do
      allow_any_instance_of(Organisations::ConversationsController).to receive(:require_conversations)
      switch_conversations(on: false)
      north.update_columns(conversations_enabled: false)
      as(author)
      remove!(conversation)
      expect(response).to have_http_status(:not_found)
      expect(gone?).to be(false)

      north.update_columns(conversations_enabled: true)
      as(author)
      remove!(conversation)
      expect(response).to have_http_status(:see_other)
      expect(gone?).to be(true)
    end
  end

  describe 'after the delete' do
    def web_doors(proposal_id:, invitation_id:)
      opening = { conversation_view: view }
      {
        'the page' => ->(id) { get organisation_conversation_path(north, id) },
        'the lane of the list' => ->(id) { get organisation_conversations_path(north, conversation: id), headers: { 'Turbo-Frame' => 'ticket_pane' } },
        'the conversation in the lane' => ->(id) { get organisation_conversation_path(north, id, frame: 'content'), headers: lane_headers },
        'a further page of posts' => ->(id) { get timeline_organisation_conversation_path(north, id, before: 2, **opening), headers: stream_headers },
        'the read' => ->(id) { patch read_organisation_conversation_path(north, id), params: { up_to: SecureRandom.uuid, **opening }, headers: stream_headers },
        'a reply' => ->(id) { post organisation_conversation_posts_path(north, id), params: { post: { body: 'Eine Antwort.' }, **opening }, headers: stream_headers },
        'a new title' => ->(id) { patch organisation_conversation_path(north, id), params: { conversation: { title: 'Neu' }, **opening }, headers: stream_headers },
        'mute' => ->(id) { patch mute_organisation_conversation_path(north, id), params: opening, headers: stream_headers },
        'archive' => ->(id) { patch archive_organisation_conversation_path(north, id), params: opening, headers: stream_headers },
        'the participants panel' => ->(id) { get new_organisation_conversation_participant_path(north, id, **opening), headers: stream_headers },
        'adding a person' => lambda { |id|
          post organisation_conversation_participants_path(north, id), params: { participant: { user_id: finn.id }, **opening }, headers: stream_headers
        },
        'removing a person' => ->(id) { delete organisation_conversation_participant_path(north, id, reader.id), params: opening, headers: stream_headers },
        'sending an invitation again' => lambda { |id|
          post resend_organisation_conversation_invitation_path(north, id, invitation_id),
               headers: { 'Turbo-Frame' => "waiting_conversation_#{id}", 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' }
        },
        'accepting a successor' => ->(id) { patch accept_organisation_conversation_successor_proposal_path(north, id, proposal_id), params: opening, headers: stream_headers },
        'declining a successor' => ->(id) { patch decline_organisation_conversation_successor_proposal_path(north, id, proposal_id), params: opening, headers: stream_headers },
        'the delete' => ->(id) { delete organisation_conversation_path(north, id) }
      }
    end

    def token_doors(pat)
      {
        'one conversation' => ->(id) { get "/api/v1/conversations/#{id}", headers: bearer(pat) },
        'its posts' => ->(id) { get "/api/v1/conversations/#{id}/posts", headers: bearer(pat) },
        'its read' => ->(id) { post "/api/v1/conversations/#{id}/read", params: { up_to: SecureRandom.uuid }.to_json, headers: json_headers(pat) },
        'a new message' => ->(id) { post "/api/v1/conversations/#{id}/posts", params: { body: 'Über den Schlüssel.' }.to_json, headers: json_headers(pat) }
      }
    end

    def rows_named(path)
      get path
      page.css('[data-conversation-row]').pluck('data-conversation-row')
    end

    def token_rows_about(pat)
      get '/api/v1/notifications', params: { status: 'all' }, headers: bearer(pat)
      expect(response).to have_http_status(:ok)
      data.select { |row| row.dig('notifiable', 'id') == conversation.id }
    end

    it 'leaves no door that finds it, for anybody who read it, and no token inbox lists a row about it' do
      pats = { reader => token_for(reader), author => token_for(author) }
      proposal_id = in_org(north) { ConversationSuccessorProposal.create!(conversation: Conversation.find(conversation.id), candidate: finn, proposed_by: third).id }
      invitation_id = in_org(north) do
        create(:invitation, organisation: north, email: 'gast@example.com', inviter: author, conversation_only: true,
                            role: Role.guest_for(north), sent_at: Time.current).tap do |sent|
          create(:conversation_invitation, conversation: Conversation.find(conversation.id), invitation: sent, added_by: author)
        end.id
      end
      pats.each do |person, pat|
        expect(token_rows_about(pat)).to be_present, "#{person.first_name} had no row about it while it stood"
        as(person)
        expect(rows_named(organisation_conversations_path(north))).to include(conversation.id)
      end

      as(author)
      remove!(conversation)
      expect(response).to have_http_status(:see_other)

      unknown = SecureRandom.uuid
      [author, reader].each do |person|
        web_doors(proposal_id: proposal_id, invitation_id: invitation_id).each do |door, request|
          answers = [conversation.id, unknown].map do |id|
            as(person)
            request.call(id)
            [response.status, response.location.to_s.gsub(id.to_s, 'ID')]
          end
          expect(answers.first).to eq(answers.last), "#{door} answered #{answers.first} to #{person.first_name} for the deleted conversation"
        end
        token_doors(pats.fetch(person)).each do |door, request|
          answers = [conversation.id, unknown].map do |id|
            request.call(id)
            [response.status, response.body.gsub(id.to_s, 'ID')]
          end
          expect(answers.first).to eq(answers.last), "#{door} answered #{answers.first} to #{person.first_name} over a token"
          expect(answers.first.first).to eq(404)
        end
        get '/api/v1/conversations', headers: bearer(pats.fetch(person))
        expect(data.pluck('id')).not_to include(conversation.id)
        expect(token_rows_about(pats.fetch(person))).to be_empty

        as(person)
        expect(rows_named(organisation_conversations_path(north))).not_to include(conversation.id)
        expect(rows_named(all_conversations_path)).not_to include(conversation.id)
      end
    end
  end
end
