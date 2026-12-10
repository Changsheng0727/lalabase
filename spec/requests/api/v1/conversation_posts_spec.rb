# frozen_string_literal: true

require 'rails_helper'

# What:  the posts of a conversation over a token (API 1.18.0, capabilities
#        conversations.posts and conversations.post): GET
#        /api/v1/conversations/:conversation_id/posts pages by the position of a
#        post, POST writes a message through the writer of the web with origin
#        `token`. Both open the conversation by the doors of the list: the read
#        rule, the switch of its organisation and the reach of the token, and
#        every refusal of them is the one 404.
# Why:   a message is read by the people in the conversation and by nobody
#        else, whatever role or project somebody holds, and a message that is
#        written cannot be taken back: a retry must not write it twice, a
#        refused write must write nothing, and the others must learn of it the
#        way they learn of a message written in the browser.
RSpec.describe 'API V1 conversation posts', :ci_guard, type: :request do
  include_context 'with conversations over a token'

  let!(:offer) { start_conversation(north, title: 'Angebot Musterprojekt', body: 'Erste.') }

  def messages_of(conversation) = posts_of(conversation).map { |post| post.plain_text_version.to_s.strip }

  describe 'GET /api/v1/conversations/:conversation_id/posts' do
    def page(conversation_id, pat = token_for, **query)
      get "/api/v1/conversations/#{conversation_id}/posts", params: query, headers: bearer(pat)
    end

    def positions = data.pluck('position')

    it 'names the picture of each author (API 1.27.0)' do
      give_picture(author)
      write(offer, from: reader, body: 'Antwort.')

      page(offer.id)

      expect(response).to have_http_status(:ok)
      expect_picture_of(data.first.dig('author', 'picture'), author)
      expect(data.second.dig('author', 'picture')).to be_nil
    end

    it 'answers the posts oldest first, each with its author, its time and its plain text' do
      second = write(offer, from: reader, body: 'Preis < 5 & "fest".')

      page(offer.id)

      expect(response).to have_http_status(:ok)
      first = posts_of(offer).first
      expect(data).to eq(
        [
          { 'id' => first.id, 'position' => 1, 'kind' => 'message', 'system_event' => nil,
            'author' => { 'id' => author.id, 'name' => 'Ada Autorin', 'picture' => nil }, 'created_at' => first.created_at.iso8601,
            'text' => 'Erste.', 'origin' => 'web' },
          { 'id' => second.id, 'position' => 2, 'kind' => 'message', 'system_event' => nil,
            'author' => { 'id' => reader.id, 'name' => 'Lea Leserin', 'picture' => nil }, 'created_at' => second.created_at.iso8601,
            'text' => 'Preis < 5 & "fest".', 'origin' => 'web' }
        ]
      )
      expect(meta).to eq('older' => false, 'newer' => false)
    end

    it 'answers a system entry with its key and without a text' do
      entry = in_org(north) do
        create(:conversation_post, :system, conversation: Conversation.find(offer.id), user: author,
                                            position: Conversation.take_post_position!(offer.id))
      end

      page(offer.id)

      expect(data.last).to include('id' => entry.id, 'kind' => 'system', 'system_event' => 'participant_added', 'text' => nil,
                                   'author' => { 'id' => author.id, 'name' => 'Ada Autorin', 'picture' => nil })
    end

    it 'does not move the read mark: reading the posts reads nothing' do
      page(offer.id)

      expect(response).to have_http_status(:ok)
      expect(read_mark(offer)).to eq(0)
    end

    context 'with five posts' do
      before { 4.times { |index| write(offer, body: "Nachricht #{index + 2}.") } }

      it 'answers the newest page first and says that older posts stand before it' do
        page(offer.id, per_page: 2)

        expect(positions).to eq([4, 5])
        expect(meta).to eq('older' => true, 'newer' => false)
      end

      it 'pages back by the position of the oldest post shown, down to the first post' do
        Prosopite.pause do
          page(offer.id, per_page: 2, before: 4)
          expect(positions).to eq([2, 3])
          expect(meta).to eq('older' => true, 'newer' => true)

          page(offer.id, per_page: 2, before: 2)
          expect(positions).to eq([1])
          expect(meta).to eq('older' => false, 'newer' => true)
        end
      end

      it 'answers what came since a position, and whether more came than the page holds' do
        Prosopite.pause do
          page(offer.id, per_page: 2, after: 2)
          expect(positions).to eq([3, 4])
          expect(meta).to eq('older' => nil, 'newer' => true)

          page(offer.id, per_page: 2, after: 4)
          expect(positions).to eq([5])
          expect(meta).to eq('older' => nil, 'newer' => false)

          page(offer.id, after: 5)
          expect(data).to eq([])
          expect(meta).to eq('older' => nil, 'newer' => false)

          page(offer.id, after: 0)
          expect(positions).to eq([1, 2, 3, 4, 5])
        end
      end

      it 'holds 30 posts on a page by default and at most 100' do
        Prosopite.pause do
          27.times { |index| write(offer, body: "Weitere #{index}.") }
          page(offer.id)
          expect(data.size).to eq(30)
          expect(meta).to eq('older' => true, 'newer' => false)

          page(offer.id, per_page: 100)
          expect(data.size).to eq(32)
        end
      end

      it 'refuses a cursor that is no position, both cursors at once and a page size out of range' do
        each_request([{ before: 'gestern' }, { after: '-1' }, { before: 2, after: 3 }, { before: '1.5' },
                      { per_page: 101 }, { per_page: 0 }, { per_page: 'alle' }]) do |query|
          page(offer.id, **query)
          expect(response).to have_http_status(:bad_request), "#{query}: #{response.status}"
          expect(response.parsed_body).to include('error' => 'bad_request', 'code' => 'invalid_input')
        end
        # The counterpart: the same request with a position and a size it takes.
        page(offer.id, before: 3, per_page: 100)
        expect(response).to have_http_status(:ok)
        expect(positions).to eq([1, 2])
      end
    end

    it 'is 404 for a conversation the token does not open, also with parameters it would refuse' do
      Prosopite.pause do
        elsewhere = start_conversation(north, to: [third], title: 'Ohne die Leserin')
        hushed = start_conversation(quiet, title: 'Abgeschaltet')
        project = in_org(north) { create(:project, organisation: north, name: 'Kiefernweg') }

        [[elsewhere.id, token_for], [hushed.id, token_for], [SecureRandom.uuid, token_for], ['kein-uuid', token_for],
         [offer.id, token_for(organisations: [south])],
         [offer.id, token_for(project_scopes: { north => [project] })]].each do |id, pat|
          page(id, pat)
          expect_not_found
          page(id, pat, before: 'gestern')
          expect_not_found
        end
        leave!(offer)
        page(offer.id)
        expect_not_found
      end
    end

    it 'answers the same conversation to the token that opens it (the counterpart of every 404)' do
      Prosopite.pause do
        page(offer.id)
        expect(response).to have_http_status(:ok)
        page(offer.id, token_for(organisations: [north]))
        expect(response).to have_http_status(:ok)
        page(offer.id, token_for(read_only: true))
        expect(response).to have_http_status(:ok)
        expect(data.pluck('text')).to eq(['Erste.'])
      end
    end

    it 'is 404 once the membership is no longer active, and answers again when it is' do
      Prosopite.pause do
        deactivate!(north)
        page(offer.id)
        expect_not_found

        Membership.where(organisation_id: north.id, user_id: reader.id).update_all(active: true)
        page(offer.id)
        expect(response).to have_http_status(:ok)
      end
    end

    it 'never answers 403: an account admin who does not take part gets the 404 too' do
      elsewhere = start_conversation(north, from: author, to: [reader], title: 'Ohne den Dritten')

      page(elsewhere.id, token_for(third))

      expect_not_found
    end

    it 'needs a token' do
      get "/api/v1/conversations/#{offer.id}/posts"

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'POST /api/v1/conversations/:conversation_id/posts' do
    def send_message(conversation_id, body, pat = token_for, seen_up_to: nil, **headers)
      payload = { body: body }
      payload[:seen_up_to] = seen_up_to unless seen_up_to.nil?
      post "/api/v1/conversations/#{conversation_id}/posts", params: payload.to_json, headers: json_headers(pat, **headers)
    end

    def refused_with(code)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include('error' => code, 'code' => 'refused', 'reason' => code)
      expect(response.parsed_body['errors']).to all(be_a(String)).and(be_present)
    end

    def unread_messages(user, organisation = north)
      in_org(organisation) { Notification.messages_unread(user, organisation).sum(:group_count) }
    end

    it 'writes the message as the web writes it, with origin token, and answers the post' do
      send_message(offer.id, "Passt.\nBis morgen < 9 Uhr.")

      expect(response).to have_http_status(:created)
      written = posts_of(offer).last
      expect(written).to have_attributes(user_id: reader.id, kind: 'message', origin: 'token', position: 2)
      expect(data).to eq(
        'id' => written.id, 'position' => 2, 'kind' => 'message', 'system_event' => nil,
        'author' => { 'id' => reader.id, 'name' => 'Lea Leserin', 'picture' => nil }, 'created_at' => written.created_at.iso8601,
        'text' => written.plain_text_version, 'origin' => 'token'
      )
      expect(data['text']).to include('Passt.').and(include('Bis morgen < 9 Uhr.'))
    end

    it 'leaves a message of the web its origin: only this door writes token' do
      write(offer, from: reader, body: 'Aus dem Browser.')
      send_message(offer.id, 'Über das Token.')

      expect(posts_of(offer).map(&:origin)).to eq(%w[web web token])
    end

    it 'tells the other participant: an unread inbox row about the conversation' do
      expect { send_message(offer.id, 'Passt.') }.to change { unread_messages(author) }.from(0).to(1)

      expect(unread_messages(reader)).to eq(1) # the first message, still unread: writing read nothing
    end

    it 'signals the open pages of the conversation, with a stamp and nothing of the message' do
      stream = Conversations::LiveSignal.stream(offer.id)
      sent_before = ActionCable.server.pubsub.broadcasts(stream).size

      send_message(offer.id, 'Geheimer Wortlaut.')

      sent = ActionCable.server.pubsub.broadcasts(stream).drop(sent_before)
      expect(sent.size).to eq(1)
      expect(sent.first).to include(Conversations::LiveSignal.stamp(conversation_id: offer.id, position: 2))
      expect(sent.first).not_to include('Geheimer Wortlaut')
    end

    it 'reads nothing by itself: without seen_up_to the mark stays where it was' do
      write(offer, body: 'Zweite.')

      send_message(offer.id, 'Antwort.')

      expect(response).to have_http_status(:created)
      expect(read_mark(offer)).to eq(0)
    end

    it 'reads up to seen_up_to and no further' do
      second = write(offer, body: 'Zweite.')
      write(offer, body: 'Dritte, nicht gezeigt.')

      send_message(offer.id, 'Antwort.', seen_up_to: second.id)

      expect(response).to have_http_status(:created)
      expect(read_mark(offer)).to eq(2)
      expect(unread_messages(reader)).to eq(1)
    end

    it 'refuses a seen_up_to that is no post of this conversation, and writes nothing' do
      other = start_conversation(south, title: 'Planung')
      foreign_post = posts_of(other).first

      each_request([foreign_post.id, SecureRandom.uuid, 'kein-uuid']) do |seen|
        send_message(offer.id, 'Antwort.', seen_up_to: seen)
        refused_with('invalid_post')
      end
      expect(messages_of(offer)).to eq(['Erste.'])
      expect(unread_messages(author)).to eq(0)
      # The counterpart: a post of the conversation is taken.
      send_message(offer.id, 'Antwort.', seen_up_to: posts_of(offer).first.id)
      expect(response).to have_http_status(:created)
      expect(read_mark(offer)).to eq(1)
    end

    it 'refuses a message without a text, and writes nothing' do
      each_request(['', "  \n ", nil, 7, ['Text'], { 'text' => 'Text' }]) do |body|
        send_message(offer.id, body)
        refused_with('blank_body')
      end
      expect(messages_of(offer)).to eq(['Erste.'])
      # The counterpart: a text is written.
      send_message(offer.id, 'Text.')
      expect(response).to have_http_status(:created)
    end

    # Bytes that are no UTF-8 never reach a controller: Rails answers them with its own
    # 400 (ActionDispatch::Request::Utils.check_param_encoding). So no request a client
    # can send reaches the actor's invalid_body. The door still answers it like every
    # refusal of the actor: here the real actor is handed a text with a broken byte.
    it 'refuses a text that is no valid UTF-8, and writes nothing' do
      broken = "Kaputt \xFF".dup.force_encoding(Encoding::UTF_8)
      allow(Actors::PostToConversation).to receive(:call).and_wrap_original do |actor, **arguments|
        actor.call(**arguments, params: { body: broken })
      end

      send_message(offer.id, 'Text.')

      refused_with('invalid_body')
      expect(messages_of(offer)).to eq(['Erste.'])
      # The counterpart: the same request with its own text is written.
      allow(Actors::PostToConversation).to receive(:call).and_call_original
      send_message(offer.id, 'Text.')
      expect(response).to have_http_status(:created)
    end

    it 'leaves raw bytes that are no UTF-8 to the 400 of the framework, and writes nothing' do
      post "/api/v1/conversations/#{offer.id}/posts", params: "{\"body\":\"Kaputt \xFF\"}".b, headers: json_headers

      expect(response).to have_http_status(:bad_request)
      expect(messages_of(offer)).to eq(['Erste.'])
    end

    it 'refuses a frozen conversation, and writes nothing' do
      in_org(north) { Conversation.where(id: offer.id).update_all(frozen_at: Time.current) }

      send_message(offer.id, 'Zu spät.')

      refused_with('frozen')
      expect(messages_of(offer)).to eq(['Erste.'])
      # The counterpart: the same conversation, not frozen, takes the message.
      in_org(north) { Conversation.where(id: offer.id).update_all(frozen_at: nil) }
      send_message(offer.id, 'Rechtzeitig.')
      expect(response).to have_http_status(:created)
    end

    it 'refuses a conversation nobody else reads any more, and writes nothing' do
      # The counterpart first: while the author still reads, the message is taken.
      send_message(offer.id, 'Hört mich jemand?')
      expect(response).to have_http_status(:created)
      leave!(offer, author)

      send_message(offer.id, 'Und jetzt?')

      refused_with('alone')
      expect(messages_of(offer)).to eq(['Erste.', 'Hört mich jemand?'])
    end

    it 'refuses a read-only token with 403 read_only for every id alike, and writes nothing' do
      token = token_for(read_only: true)

      each_request([offer.id, SecureRandom.uuid]) do |id|
        send_message(id, 'Nur lesen.', token)
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body).to eq('error' => 'forbidden', 'code' => 'read_only')
      end
      expect(messages_of(offer)).to eq(['Erste.'])
      # The counterpart: the same request with a writing token writes.
      send_message(offer.id, 'Schreiben.')
      expect(response).to have_http_status(:created)
    end

    it 'is 404 for a conversation the token does not open, and writes nothing' do
      Prosopite.pause do
        elsewhere = start_conversation(north, to: [third], title: 'Ohne die Leserin')
        hushed = start_conversation(quiet, title: 'Abgeschaltet')
        project = in_org(north) { create(:project, organisation: north, name: 'Kiefernweg') }

        [[elsewhere.id, token_for], [hushed.id, token_for], [SecureRandom.uuid, token_for], ['kein-uuid', token_for],
         [offer.id, token_for(organisations: [south])],
         [offer.id, token_for(project_scopes: { north => [project] })],
         [elsewhere.id, token_for(author, organisations: [south])]].each do |id, pat|
          send_message(id, 'Darf nicht ankommen.', pat)
          expect_not_found
        end
        deactivate!(north)
        send_message(offer.id, 'Darf nicht ankommen.')
        expect_not_found

        [offer, elsewhere, hushed].each { |conversation| expect(messages_of(conversation)).not_to include('Darf nicht ankommen.') }
      end
    end

    it 'never answers 403 forbidden: somebody who left between the lookup and the write gets the 404' do
      allow(Actors::PostToConversation).to receive(:call).and_wrap_original do |original, **arguments|
        leave!(offer)
        original.call(**arguments)
      end

      send_message(offer.id, 'Zu spät.')

      expect_not_found
      expect(messages_of(offer)).to eq(['Erste.'])
    end

    it 'answers 404, not 403, when the policy says no after the lookup said yes' do
      allow_any_instance_of(ConversationPolicy).to receive(:create_post?).and_return(false)

      send_message(offer.id, 'Zu spät.')

      expect_not_found
      expect(messages_of(offer)).to eq(['Erste.'])
    end

    it 'answers an unexpected failure as production does, without the text of the exception' do
      allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)
      allow(Posts::PlainTextBody).to receive(:call).and_raise(StandardError, 'Interner Wortlaut')

      send_message(offer.id, 'Text.')

      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).not_to include('Interner Wortlaut')
      expect(messages_of(offer)).to eq(['Erste.'])
    end

    describe 'with an Idempotency-Key' do
      it 'writes one message for a request sent twice and answers both alike' do
        Prosopite.pause do
          token = token_for
          answers = Array.new(2) do
            send_message(offer.id, 'Nur einmal.', token, 'Idempotency-Key' => 'post-key-0001')
            [response.status, response.parsed_body]
          end

          expect(answers.first.first).to eq(201)
          expect(answers.second).to eq(answers.first)
          expect(messages_of(offer)).to eq(['Erste.', 'Nur einmal.'])
          expect(unread_messages(author)).to eq(1)
        end
      end

      it 'writes twice without a key, and twice with two keys' do
        Prosopite.pause do
          token = token_for
          2.times { send_message(offer.id, 'Ohne Schlüssel.', token) }
          send_message(offer.id, 'Mit Schlüssel.', token, 'Idempotency-Key' => 'post-key-0002')
          send_message(offer.id, 'Mit Schlüssel.', token, 'Idempotency-Key' => 'post-key-0003')

          expect(messages_of(offer)).to eq(['Erste.', 'Ohne Schlüssel.', 'Ohne Schlüssel.', 'Mit Schlüssel.', 'Mit Schlüssel.'])
        end
      end

      it 'refuses the key with another message, and writes nothing more' do
        Prosopite.pause do
          token = token_for
          send_message(offer.id, 'Erste Fassung.', token, 'Idempotency-Key' => 'post-key-0004')
          send_message(offer.id, 'Zweite Fassung.', token, 'Idempotency-Key' => 'post-key-0004')

          expect(response).to have_http_status(:unprocessable_content)
          expect(response.parsed_body).to include('error' => 'idempotency_key_reused', 'code' => 'invalid_input')
          expect(messages_of(offer)).to eq(['Erste.', 'Erste Fassung.'])
        end
      end

      # A refusal that comes after the message was built (seen_up_to is read
      # behind it) takes the message back with a key as it does without one.
      it 'writes nothing for a request that is refused late, and the corrected retry writes once' do
        Prosopite.pause do
          token = token_for
          send_message(offer.id, 'Antwort.', token, seen_up_to: SecureRandom.uuid, 'Idempotency-Key' => 'post-key-0011')
          refused_with('invalid_post')
          expect(messages_of(offer)).to eq(['Erste.'])
          expect(unread_messages(author)).to eq(0)

          send_message(offer.id, 'Antwort.', token, seen_up_to: posts_of(offer).first.id, 'Idempotency-Key' => 'post-key-0011')
          expect(response).to have_http_status(:created)
          expect(messages_of(offer)).to eq(['Erste.', 'Antwort.'])
        end
      end

      # The store remembers after the write. Both commit together, so a
      # process that dies in between leaves no message without its key.
      it 'keeps no message whose answer it could not remember, so the retry writes it once' do
        Prosopite.pause do
          token = token_for
          failures = [RuntimeError.new('the store is gone')]
          allow_any_instance_of(Mcp::IdempotencyStore).to receive(:remember).and_wrap_original do |original, *arguments|
            (failure = failures.shift) ? raise(failure) : original.call(*arguments)
          end

          expect { send_message(offer.id, 'Nur einmal gemeint.', token, 'Idempotency-Key' => 'post-key-0010') }
            .to raise_error(RuntimeError, 'the store is gone')
          expect(messages_of(offer)).to eq(['Erste.'])
          expect(unread_messages(author)).to eq(0)

          send_message(offer.id, 'Nur einmal gemeint.', token, 'Idempotency-Key' => 'post-key-0010')
          expect(response).to have_http_status(:created)
          expect(messages_of(offer)).to eq(['Erste.', 'Nur einmal gemeint.'])
          expect(unread_messages(author)).to eq(1)
        end
      end

      it 'keeps a key free after a refusal, so the corrected retry writes' do
        Prosopite.pause do
          token = token_for
          in_org(north) { Conversation.where(id: offer.id).update_all(frozen_at: Time.current) }
          send_message(offer.id, 'Später.', token, 'Idempotency-Key' => 'post-key-0005')
          refused_with('frozen')

          in_org(north) { Conversation.where(id: offer.id).update_all(frozen_at: nil) }
          send_message(offer.id, 'Später.', token, 'Idempotency-Key' => 'post-key-0005')
          expect(response).to have_http_status(:created)
          expect(messages_of(offer)).to eq(['Erste.', 'Später.'])
        end
      end

      it 'keeps the keys of two tokens apart' do
        Prosopite.pause do
          send_message(offer.id, 'Von der Leserin.', token_for, 'Idempotency-Key' => 'post-key-0006')
          send_message(offer.id, 'Von der Autorin.', token_for(author), 'Idempotency-Key' => 'post-key-0006')

          expect(response).to have_http_status(:created)
          expect(messages_of(offer)).to eq(['Erste.', 'Von der Leserin.', 'Von der Autorin.'])
        end
      end

      it 'refuses a key the store cannot hold before anything is written' do
        send_message(offer.id, 'Text.', token_for, 'Idempotency-Key' => 'k' * 5000)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body).to include('error' => 'invalid_idempotency_key')
        expect(messages_of(offer)).to eq(['Erste.'])
      end
    end

    it 'needs a token' do
      post "/api/v1/conversations/#{offer.id}/posts", params: { body: 'Text.' }.to_json,
                                                      headers: { 'Content-Type' => 'application/json' }

      expect(response).to have_http_status(:unauthorized)
      expect(messages_of(offer)).to eq(['Erste.'])
    end
  end
end
