# frozen_string_literal: true

require 'rails_helper'

# What:  POST /api/v1/organisations/:organisation_id/conversations (API 1.20,
#        conversations.create): a new conversation with its first message, written
#        by the writer of the web (Actors::StartConversation) with origin `token`,
#        answered with its head as conversations.show answers it.
# Why:   who takes part is the right to read, so every recipient is looked up among
#        the people the owner may write to, and an id of somebody the owner may not
#        see refuses exactly like an id of nobody: the answer tells nothing about who
#        is a member. A project is a label the owner may only name when they see it.
#        A conversation that is written cannot be taken back: a refused start writes
#        nothing, and a retry with its key starts no second one. The organisation is
#        opened by the doors of the conversations, every refusal of them is the one
#        404, and a read-only token is refused before anything is read.
# How:   each refusal stands beside the same request getting through, and "nothing
#        written" is counted.
RSpec.describe 'API V1 a new conversation', :ci_guard, type: :request do
  include_context 'with conversations over a token'

  let(:project_a) { in_org(north) { create(:project, organisation: north, name: 'Projekt Ahorn') } }
  let(:project_b) { in_org(north) { create(:project, organisation: north, name: 'Projekt Birke') } }
  let(:south_project) { in_org(south) { create(:project, organisation: south, name: 'Projekt Eiche') } }
  let(:external) { member_with_project('Eva', 'Extern', project_a) }
  let(:partner) { member_with_project('Paul', 'Partner', project_a) }
  let(:other_side) { member_with_project('Bea', 'Beispiel', project_b) }

  before { Prosopite.pause { [external, partner, other_side, south_project] } }

  def member_with_project(first_name, last_name, project)
    Prosopite.pause do
      create(:user, first_name: first_name, last_name: last_name).tap do |user|
        make_token_owner_a_member(user, north, projects: [project])
      end
    end
  end

  def start(organisation = north, pat = token_for, key: nil, **body)
    id = organisation.is_a?(String) ? organisation : organisation.id
    headers = key ? json_headers(pat, 'Idempotency-Key' => key) : json_headers(pat)
    post "/api/v1/organisations/#{id}/conversations", params: body.to_json, headers: headers
  end

  def counts
    Prosopite.pause do
      ActsAsTenant.without_tenant do
        { conversations: Conversation.count, participants: ConversationParticipant.count,
          posts: ConversationPost.count, rows: Notification.count }
      end
    end
  end

  def started = Prosopite.pause { ActsAsTenant.without_tenant { Conversation.find(data['id']) } }

  def refused_with(code)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include('error' => code, 'code' => 'refused', 'reason' => code)
    expect(response.parsed_body['errors']).to eq([I18n.t("services.actors.conversations.#{code}")])
  end

  def unread_messages(user, organisation = north)
    Prosopite.pause { in_org(organisation) { Notification.messages_unread(user, organisation).sum(:group_count) } }
  end

  describe 'a conversation that is started' do
    it 'starts it with its first message, origin token, and answers its head as conversations.show does' do
      start(north, token_for, recipient_ids: [author.id], title: 'Angebot Musterprojekt', body: "Guten Morgen.\nBis bald.")

      expect(response).to have_http_status(:created)
      created = response.parsed_body['data']
      expect(created).to include('title' => 'Angebot Musterprojekt', 'organisation' => { 'id' => north.id, 'name' => 'Nordwerk Beispiel' },
                                 'project' => nil, 'state' => 'open', 'unread' => 0, 'last_post_position' => 1)
      # Rows that came in one insert stand in the order of their ids (Conversation#people).
      expect(created['people']).to contain_exactly({ 'id' => reader.id, 'name' => 'Lea Leserin', 'picture' => nil },
                                                   { 'id' => author.id, 'name' => 'Ada Autorin', 'picture' => nil })
      expect(created['last_message']).to eq('text' => "Guten Morgen.\nBis bald.", 'author' => { 'id' => reader.id, 'name' => 'Lea Leserin', 'picture' => nil },
                                            'own' => true)
      expect(posts_of(started).map(&:origin)).to eq(['token'])

      get "/api/v1/conversations/#{created['id']}", headers: bearer
      expect(response.parsed_body['data']).to eq(created)
    end

    it 'labels it with a project the owner sees in that organisation' do
      start(north, token_for(external, organisations: [north]), recipient_ids: [partner.id], body: 'Hallo.', project_id: project_a.id)

      expect(response).to have_http_status(:created)
      expect(data['project']).to eq('id' => project_a.id, 'name' => 'Projekt Ahorn')
    end

    it 'tells the recipients as the web does: an unread inbox row for each, none for the owner' do
      start(north, token_for, recipient_ids: [author.id, third.id], body: 'Bitte ansehen.')

      expect(response).to have_http_status(:created)
      expect([unread_messages(author), unread_messages(third), unread_messages(reader)]).to eq([1, 1, 0])
    end

    it 'signals the open pages of the conversation, with a stamp and nothing of the message' do
      sent = []
      allow(Conversations::LiveSignal).to receive(:call).and_wrap_original do |signal, **arguments|
        sent << arguments
        signal.call(**arguments)
      end

      start(north, token_for, recipient_ids: [author.id], body: 'Geheimer Wortlaut.')

      expect(response).to have_http_status(:created)
      expect(sent).to eq([{ conversation_id: data['id'], position: 1, organisation: north }])
    end

    it 'takes a title as the web does: trimmed, blank is none, at most 255 characters' do
      each_request([['  Planung  ', 'Planung'], ['   ', nil], ['x' * 255, 'x' * 255]]) do |given, kept|
        start(north, token_for, recipient_ids: [author.id], body: 'Hallo.', title: given)
        expect(response).to have_http_status(:created)
        expect(data['title']).to eq(kept)
      end
      before = counts
      start(north, token_for, recipient_ids: [author.id], body: 'Hallo.', title: 'x' * 256)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include('error' => 'validation_failed', 'code' => 'invalid_input')
      expect(counts).to eq(before)
    end

    it 'counts an id twice and the owner\'s own id once among the recipients' do
      start(north, token_for, recipient_ids: [author.id, author.id.upcase, reader.id], body: 'Hallo.')

      expect(response).to have_http_status(:created)
      expect(data['people'].pluck('id')).to contain_exactly(reader.id, author.id)
    end
  end

  describe 'recipients it refuses' do
    it 'refuses a start without anybody besides the owner, and writes nothing' do
      before = counts

      each_request([[], [reader.id], nil, '']) do |ids|
        start(north, token_for, recipient_ids: ids, body: 'Hallo.')
        refused_with('no_recipients')
      end
      expect(counts).to eq(before)
      # The counterpart: one recipient besides the owner.
      start(north, token_for, recipient_ids: [author.id], body: 'Hallo.')
      expect(response).to have_http_status(:created)
    end

    it 'refuses an entry that is no id, and writes nothing' do
      before = counts

      each_request([['kein-uuid'], [author.id, 'kein-uuid'], [{ 'id' => author.id }], [7]]) do |ids|
        start(north, token_for, recipient_ids: ids, body: 'Hallo.')
        refused_with('invalid_recipient')
      end
      expect(counts).to eq(before)
      # The counterpart: a single id that is no list is a list of one.
      start(north, token_for, recipient_ids: author.id, body: 'Hallo.')
      expect(response).to have_http_status(:created)
    end

    it 'refuses the id of a member the owner may not see exactly like the id of nobody, and writes nothing' do
      pat = token_for(external, organisations: [north])
      before = counts

      start(north, pat, recipient_ids: [other_side.id], body: 'Hallo.')
      hidden = response.parsed_body
      refused_with('invalid_recipient')
      start(north, pat, recipient_ids: [SecureRandom.uuid], body: 'Hallo.')
      refused_with('invalid_recipient')
      expect(response.parsed_body).to eq(hidden)
      start(north, pat, recipient_ids: [partner.id, other_side.id], body: 'Hallo.')
      expect(response.parsed_body).to eq(hidden)
      expect(counts).to eq(before)
      # The counterpart: a member of the same project.
      start(north, pat, recipient_ids: [partner.id], body: 'Hallo.')
      expect(response).to have_http_status(:created)
    end

    it 'refuses a member of another organisation and one whose membership ended' do
      outsider = create(:user, first_name: 'Olga', last_name: 'Ohne')
      make_token_owner_a_member(outsider, south)
      deactivate!(north, partner)

      each_request([outsider, partner]) do |person|
        start(north, token_for(author), recipient_ids: [person.id], body: 'Hallo.')
        refused_with('invalid_recipient')
      end
      # The counterpart: an active member of this organisation.
      start(north, token_for(author), recipient_ids: [external.id], body: 'Hallo.')
      expect(response).to have_http_status(:created)
    end
  end

  # The form of the web may invite an address as a guest (Conversations::GuestInvitation);
  # a token never does. An address a client sends is no recipient: in the list of the
  # web form's field it is not read at all, among the ids it is refused like any value
  # that is no id. Either way no invitation is written and no mail goes out.
  describe 'addresses' do
    def invitations = Prosopite.pause { ActsAsTenant.without_tenant { Invitation.count } }

    it 'reads no invite_emails: the start goes to the recipients alone, and nobody is invited' do
      before = invitations

      with_test_queue_adapter do
        expect do
          start(north, token_for, recipient_ids: [author.id], invite_emails: ['gast@example.com'], body: 'Hallo.')
        end.not_to have_enqueued_mail(InvitationMailer, :invite_email)
      end

      expect(response).to have_http_status(:created)
      expect(invitations).to eq(before)
      expect(response.parsed_body['data']['people'].pluck('id')).to contain_exactly(reader.id, author.id)
    end

    it 'refuses a start with addresses alone like one without anybody, and writes nothing' do
      before = [counts, invitations]

      start(north, token_for, recipient_ids: [], invite_emails: ['gast@example.com'], body: 'Hallo.')

      refused_with('no_recipients')
      expect([counts, invitations]).to eq(before)
    end

    it 'refuses an address among the ids like an entry that is no id, and writes nothing' do
      before = [counts, invitations]

      start(north, token_for, recipient_ids: [author.id, 'gast@example.com'], body: 'Hallo.')

      refused_with('invalid_recipient')
      expect([counts, invitations]).to eq(before)
    end
  end

  describe 'projects it refuses' do
    it 'refuses a project of another organisation, one the owner may not see and one out of the token, and writes nothing' do
      before = counts

      each_request([[token_for(author), south_project], [token_for(external, organisations: [north]), project_b],
                    [token_for(author, organisations: [north]), south_project], [token_for(author), SecureRandom.uuid],
                    [token_for(author), 'kein-uuid']]) do |pat, project|
        start(north, pat, recipient_ids: [partner.id], body: 'Hallo.', project_id: project.is_a?(String) ? project : project.id)
        refused_with('invalid_project')
      end
      expect(counts).to eq(before)
      # The counterpart: a project of this organisation the owner sees.
      start(north, token_for(author), recipient_ids: [partner.id], body: 'Hallo.', project_id: project_b.id)
      expect(response).to have_http_status(:created)
      # The project of the other organisation is the owner's to name there.
      start(south, token_for(author), recipient_ids: [reader.id], body: 'Hallo.', project_id: south_project.id)
      expect(response).to have_http_status(:created)
    end
  end

  describe 'a text it refuses' do
    it 'refuses a start without a text, and writes nothing' do
      before = counts

      each_request(['', "  \n ", nil, 7, ['Text'], { 'text' => 'Text' }]) do |body|
        start(north, token_for, recipient_ids: [author.id], body: body)
        refused_with('blank_body')
      end
      expect(counts).to eq(before)
      # The counterpart: a text.
      start(north, token_for, recipient_ids: [author.id], body: 'Text.')
      expect(response).to have_http_status(:created)
    end

    # Raw bytes that are no UTF-8 never reach a controller (Rails answers its own 400), so
    # the real actor is handed a broken text, as in conversation_posts_spec.rb.
    it 'refuses a text that is no valid UTF-8, and writes nothing' do
      broken = "Kaputt \xFF".dup.force_encoding(Encoding::UTF_8)
      allow(Actors::PostToConversation).to receive(:call).and_wrap_original do |actor, **arguments|
        actor.call(**arguments, params: { body: broken })
      end
      before = counts

      start(north, token_for, recipient_ids: [author.id], body: 'Text.')

      refused_with('invalid_body')
      expect(counts).to eq(before)
      # The counterpart: the same request with its own text.
      allow(Actors::PostToConversation).to receive(:call).and_call_original
      start(north, token_for, recipient_ids: [author.id], body: 'Text.')
      expect(response).to have_http_status(:created)
    end
  end

  describe 'who is answered' do
    it 'refuses a read-only token with 403 before anything is read or written, for every organisation' do
      allow(Conversations).to receive(:organisations_for).and_call_original
      allow(Actors::StartConversation).to receive(:call).and_call_original
      before = counts

      each_request([north, quiet, SecureRandom.uuid, 'kein-uuid']) do |organisation|
        start(organisation, token_for(read_only: true), recipient_ids: [author.id], body: 'Hallo.', key: 'read-only-0001')
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body).to eq('error' => 'forbidden', 'code' => 'read_only')
      end
      expect(Conversations).not_to have_received(:organisations_for)
      expect(Actors::StartConversation).not_to have_received(:call)
      expect(counts).to eq(before)
      # The counterpart: the same request with a token that may write.
      start(north, token_for, recipient_ids: [author.id], body: 'Hallo.', key: 'read-only-0001')
      expect(response).to have_http_status(:created)
    end

    it 'answers 404 where conversations are off, for a token that does not reach the organisation or only some projects of it' do
      before = counts

      each_request([[quiet, token_for], [north, token_for(organisations: [south])],
                    [north, token_for(project_scopes: { north => [project_a] })]]) do |organisation, pat|
        start(organisation, pat, recipient_ids: [author.id], body: 'Hallo.')
        expect_not_found
      end
      expect(counts).to eq(before)
      # The counterpart: a token that reaches every project of an organisation where they are on.
      start(north, token_for(organisations: [north]), recipient_ids: [author.id], body: 'Hallo.')
      expect(response).to have_http_status(:created)
    end

    it 'answers 404 for an organisation the owner is no active member of, an unknown id and a malformed one' do
      elsewhere = create(:organisation, name: 'Fremdwerk Probe', conversations_enabled: true)
      deactivate!(south)
      before = counts

      each_request([south, elsewhere, SecureRandom.uuid, 'kein-uuid']) do |organisation|
        start(organisation, token_for(organisations: [north, south, quiet, elsewhere]), recipient_ids: [author.id], body: 'Hallo.')
        expect_not_found
      end
      expect(counts).to eq(before)
      start(north, token_for, recipient_ids: [author.id], body: 'Hallo.')
      expect(response).to have_http_status(:created)
    end

    it 'answers 404 when the writer finds the owner may not start one after the door let them in' do
      allow(ConversationPolicy).to receive(:new).and_wrap_original do |policy, user, record|
        policy.call(user, record).tap do |rule|
          allow(rule).to receive(:create?).and_return(false) if record.is_a?(Conversation)
        end
      end
      before = counts

      start(north, token_for, recipient_ids: [author.id], body: 'Hallo.')

      expect_not_found
      expect(counts).to eq(before)
      # The counterpart: the writer lets them through.
      allow(ConversationPolicy).to receive(:new).and_call_original
      start(north, token_for, recipient_ids: [author.id], body: 'Hallo.')
      expect(response).to have_http_status(:created)
    end

    it 'answers 401 without a token' do
      payload = { recipient_ids: [author.id], body: 'Hallo.' }.to_json
      post "/api/v1/organisations/#{north.id}/conversations", params: payload, headers: { 'Content-Type' => 'application/json' }

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'a retry with its key' do
    it 'answers the first answer again and starts no second conversation' do
      pat = token_for
      start(north, pat, key: 'start-key-0001', recipient_ids: [author.id], body: 'Nur einmal.')
      first = response.parsed_body
      before = counts

      start(north, pat, key: 'start-key-0001', recipient_ids: [author.id], body: 'Nur einmal.')

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to eq(first)
      expect(counts).to eq(before)
      # The counterpart: another key starts another conversation.
      start(north, pat, key: 'start-key-0002', recipient_ids: [author.id], body: 'Nur einmal.')
      expect(response).to have_http_status(:created)
      expect(data['id']).not_to eq(first.dig('data', 'id'))
    end

    it 'refuses the key with other bytes, and writes nothing' do
      pat = token_for
      start(north, pat, key: 'start-key-0003', recipient_ids: [author.id], body: 'Erste Fassung.')
      before = counts

      start(north, pat, key: 'start-key-0003', recipient_ids: [author.id], body: 'Zweite Fassung.')

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include('error' => 'idempotency_key_reused', 'code' => 'invalid_input')
      expect(counts).to eq(before)
    end

    it 'leaves the key of a refused start free for the corrected retry' do
      pat = token_for
      start(north, pat, key: 'start-key-0004', recipient_ids: [], body: 'Hallo.')
      refused_with('no_recipients')

      start(north, pat, key: 'start-key-0004', recipient_ids: [author.id], body: 'Hallo.')

      expect(response).to have_http_status(:created)
    end
  end
end
