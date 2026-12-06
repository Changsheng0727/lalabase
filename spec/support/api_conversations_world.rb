# frozen_string_literal: true

# The small world the specs of the conversations over a token share
# (spec/requests/api/v1/conversation*_spec.rb): two organisations in which
# conversations are on, one in which they are off, a reader who is a plain
# member of all three (no role right, no project), two colleagues who are
# account admins (so anybody may write to them, Conversations::Recipients), and
# the helpers that write through the actors of the web, as a browser would.
RSpec.shared_context 'with conversations over a token' do
  let(:north) { create(:organisation, name: 'Nordwerk Beispiel', conversations_enabled: true) }
  let(:south) { create(:organisation, name: 'Suedhof Muster', conversations_enabled: true) }
  let(:quiet) { create(:organisation, name: 'Stillbach Probe') }
  let(:reader) { create(:user, first_name: 'Lea', last_name: 'Leserin') }
  let(:author) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:third) { create(:user, first_name: 'Ben', last_name: 'Dritter') }

  before do
    Prosopite.pause do
      [north, south, quiet].each do |organisation|
        make_token_owner_a_member(reader, organisation)
        in_org(organisation) do
          role = create(:admin_role, organisation: organisation)
          [author, third].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
        end
      end
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def in_org(organisation, &) = ActsAsTenant.with_tenant(organisation, &)

  # Several requests of one example: the same statements again are no N+1.
  # A single request is still scanned in the examples that send one.
  def each_request(items, &) = Prosopite.pause { items.each(&) }

  # A conversation `from` starts with `to`, with its first message.
  def start_conversation(organisation, from: author, to: [reader], title: 'Angebot Musterprojekt', body: 'Guten Morgen.', project: nil)
    Prosopite.pause do
      in_org(organisation) do
        Actors::StartConversation.call(
          organisation: organisation, current_user: from,
          params: { title: title, body: body, recipient_ids: Array(to).map(&:id), project_id: project&.id }
        ).then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
      end
    end
  end

  # A further message, written as the web writes it. => the post
  def write(conversation, from: author, body: 'Noch etwas.')
    Prosopite.pause do
      in_org(conversation.organisation) do
        Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body }, current_user: from)
                                  .then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
      end
    end
  end

  def posts_of(conversation)
    in_org(conversation.organisation) { ConversationPost.where(conversation_id: conversation.id).in_order.to_a }
  end

  def read_mark(conversation, user = reader)
    in_org(conversation.organisation) do
      ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: user.id).last_read_position
    end
  end

  # The participation ends as the model says it ends: the row goes.
  def leave!(conversation, user = reader)
    in_org(conversation.organisation) { ConversationParticipant.where(conversation_id: conversation.id, user_id: user.id).delete_all }
  end

  def deactivate!(organisation, user = reader)
    Membership.where(organisation_id: organisation.id, user_id: user.id).update_all(active: false)
  end

  # A token of `user`. project_scopes ({ organisation => [projects] }) limits
  # an organisation to those projects.
  def token_for(user = reader, organisations: [north, south, quiet], read_only: false, project_scopes: {})
    build(:personal_access_token, user: user, organisations: organisations, read_only: read_only,
                                  project_scopes: project_scopes).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  # A device token as the sign-in makes it: every organisation of its owner, writing.
  def device_token(user = reader)
    build(:personal_access_token, :app_session, user: user).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  def bearer(pat = token_for)
    { 'Authorization' => "Bearer #{pat.token}" }
  end

  def json_headers(pat = token_for, **extra)
    bearer(pat).merge('Content-Type' => 'application/json', **extra)
  end

  def data = response.parsed_body['data']
  def meta = response.parsed_body['meta']

  # The one answer of every conversation the token does not open.
  def expect_not_found
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq('error' => 'not_found', 'code' => 'not_found')
  end
end
