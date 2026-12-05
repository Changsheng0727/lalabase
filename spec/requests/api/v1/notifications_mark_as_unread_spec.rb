# frozen_string_literal: true

require 'rails_helper'

# What:  POST /api/v1/notifications/:id/mark_as_unread (API 1.17.0, capability
#        notifications.mark_as_unread). A read row of the token's owner becomes
#        unread again. An unread row and an archived row stay as they are, and
#        the answer names the state the row is in. The row is found the way
#        mark_as_read finds it: the owner's in-app row inside the token's reach
#        and the person's current rights, everything else a 404.
# Why:   a client offers "mark as unread" beside "mark as read" and "archive".
#        Neither a retry nor an archive that lands at the same moment may bring
#        an archived row back into the inbox, and a repeat of one request must
#        change nothing a second time.
RSpec.describe 'API V1 notifications mark_as_unread', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { in_org { create(:project, organisation: organisation) } }
  let(:other_project) { in_org { create(:project, organisation: organisation) } }
  let(:ticket) { in_org { create(:ticket, project: project, organisation: organisation, creator: user) } }

  before { make_token_owner_a_member(user, organisation, projects: [project]) }
  after { ActsAsTenant.current_tenant = nil }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def token(read_only: false, **scopes)
    build(:personal_access_token, user: user, organisations: [organisation], read_only: read_only, **scopes).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  let(:write_token) { token }

  def headers(pat = write_token, key: nil)
    { 'Authorization' => "Bearer #{pat.token}" }.merge(key ? { 'Idempotency-Key' => key } : {})
  end

  def row(state:, read_at: nil, **attributes)
    in_org do
      create(:notification, recipient: user, organisation: organisation, notifiable: ticket, project: project,
                            state: state, read_at: read_at, **attributes)
    end
  end

  def unread!(notification, pat = write_token, key: nil)
    post "/api/v1/notifications/#{notification.id}/mark_as_unread", headers: headers(pat, key: key)
  end

  def data = response.parsed_body['data']

  def listed_ids(status: 'unread')
    get '/api/v1/notifications', params: { status: status }, headers: headers
    response.parsed_body['data'].pluck('id')
  end

  describe 'a row of the owner' do
    it 'brings a read row back to unread and answers its id, state and read_at' do
      read = row(state: 'read', read_at: 2.hours.ago)

      unread!(read)

      expect(response).to have_http_status(:ok)
      expect(data).to eq('id' => read.id, 'state' => 'queued', 'read_at' => nil)
      expect(read.reload).to have_attributes(state: 'queued', read_at: nil)
    end

    it 'lists the row under unread again and counts it' do
      read = row(state: 'read', read_at: 2.hours.ago)
      expect(listed_ids).not_to include(read.id)

      unread!(read)

      expect(listed_ids).to include(read.id)
      expect(response.parsed_body.dig('meta', 'unread_total')).to eq(1)
    end

    it 'leaves an unread row as it is and writes nothing' do
      delivered = row(state: 'delivered')
      before = delivered.reload.updated_at

      unread!(delivered)

      expect(response).to have_http_status(:ok)
      expect(data).to eq('id' => delivered.id, 'state' => 'delivered', 'read_at' => nil)
      expect(delivered.reload).to have_attributes(state: 'delivered', updated_at: before)
    end

    it 'leaves an archived row archived and says so, while a read row beside it becomes unread' do
      archived_at = 3.hours.ago.change(usec: 0)
      read_at = 4.hours.ago.change(usec: 0)
      archived = row(state: 'archived', read_at: read_at, archived_at: archived_at)
      read = row(state: 'read', read_at: 2.hours.ago)

      unread!(archived)
      expect(response).to have_http_status(:ok)
      expect(data).to eq('id' => archived.id, 'state' => 'archived', 'read_at' => archived.reload.read_at.iso8601)
      expect(archived.read_at).to eq(read_at)
      expect(archived).to have_attributes(state: 'archived', archived_at: archived_at)
      expect(listed_ids(status: 'all')).not_to include(archived.id)

      unread!(read)
      expect(data['state']).to eq('queued')
    end
  end

  describe 'refusals, each beside the answer it refuses' do
    it 'refuses a read-only token with 403 read_only and leaves the row read; a write token marks it unread' do
      read = row(state: 'read', read_at: 2.hours.ago)

      unread!(read, token(read_only: true))
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq('error' => 'forbidden', 'code' => 'read_only')
      expect(read.reload.state).to eq('read')

      unread!(read)
      expect(response).to have_http_status(:ok)
      expect(read.reload.state).to eq('queued')
    end

    it "answers another person's row and a missing id alike with 404; the own row answers 200" do
      stranger = create(:user)
      foreign = in_org do
        create(:notification, recipient: stranger, organisation: organisation, notifiable: ticket, state: 'read',
                              read_at: 1.hour.ago)
      end

      post "/api/v1/notifications/#{foreign.id}/mark_as_unread", headers: headers
      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq('application/json')
      foreign_body = response.body
      expect(foreign.reload.state).to eq('read')

      post "/api/v1/notifications/#{SecureRandom.uuid}/mark_as_unread", headers: headers
      expect(response).to have_http_status(:not_found)
      expect(response.body).to eq(foreign_body)
      expect(response.parsed_body).to eq('error' => 'not_found', 'code' => 'not_found')

      own = row(state: 'read', read_at: 1.hour.ago)
      unread!(own)
      expect(response).to have_http_status(:ok)
    end

    it 'answers 404 for an id that is no UUID; a UUID of an own row answers 200' do
      post '/api/v1/notifications/not-a-uuid/mark_as_unread', headers: headers
      expect(response).to have_http_status(:not_found)

      unread!(row(state: 'read', read_at: 1.hour.ago))
      expect(response).to have_http_status(:ok)
    end

    it "answers 404 for the owner's row in an organisation outside the token and leaves it read" do
      outside = ActsAsTenant.with_tenant(other_organisation) do
        create(:notification, recipient: user, organisation: other_organisation, state: 'read', read_at: 1.hour.ago)
      end
      make_token_owner_a_member(user, other_organisation)

      unread!(outside)
      expect(response).to have_http_status(:not_found)
      expect(outside.reload.state).to eq('read')

      unread!(row(state: 'read', read_at: 1.hour.ago))
      expect(response).to have_http_status(:ok)
    end

    it "answers 404 for a row of a project the token does not link; the linked project's row answers 200" do
      make_token_owner_a_member(user, organisation, projects: [other_project])
      limited = token(project_scopes: { organisation => [project] })
      unlinked = row(state: 'read', read_at: 1.hour.ago, project: other_project)
      linked = row(state: 'read', read_at: 1.hour.ago)

      unread!(unlinked, limited)
      expect(response).to have_http_status(:not_found)
      expect(unlinked.reload.state).to eq('read')

      unread!(linked, limited)
      expect(response).to have_http_status(:ok)
      expect(linked.reload.state).to eq('queued')
    end

    it 'answers 404 for an e-mail row of the owner; the in-app row of the same event answers 200' do
      email = row(state: 'read', read_at: 1.hour.ago, channel: 'email')
      in_app = row(state: 'read', read_at: 1.hour.ago)

      unread!(email)
      expect(response).to have_http_status(:not_found)
      expect(email.reload.state).to eq('read')

      unread!(in_app)
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'Idempotency-Key' do
    it 'replays the first answer for the same key and changes nothing a second time' do
      read = row(state: 'read', read_at: 2.hours.ago)

      unread!(read, key: 'unread-a-1')
      first = [response.status, response.body]
      expect(first.first).to eq(200)

      # The row is read again by another way; the same request repeated must not undo that.
      in_org { read.reload.mark_as_read! }
      unread!(read, key: 'unread-a-1')

      expect([response.status, response.body]).to eq(first)
      expect(read.reload.state).to eq('read')

      unread!(read, key: 'unread-a-2')
      expect(read.reload.state).to eq('queued')
    end

    it 'refuses the same key for another row with 422; a fresh key marks that row' do
      first = row(state: 'read', read_at: 2.hours.ago)
      second = row(state: 'read', read_at: 2.hours.ago)
      unread!(first, key: 'unread-b-1')

      unread!(second, key: 'unread-b-1')
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include('error' => 'idempotency_key_reused', 'code' => 'invalid_input')
      expect(second.reload.state).to eq('read')

      unread!(second, key: 'unread-b-2')
      expect(response).to have_http_status(:ok)
      expect(second.reload.state).to eq('queued')
    end
  end

  describe 'a change that commits before the write takes the row lock' do
    def before_change(&block)
      allow(Actors::ChangeNotificationRowState).to receive(:call).and_wrap_original do |original, **args|
        in_org(&block)
        original.call(**args)
      end
    end

    it 'leaves the row archived when an archive lands before mark_as_unread writes' do
      read = row(state: 'read', read_at: 2.hours.ago)
      before_change { read.archive! }

      unread!(read)

      expect(response).to have_http_status(:ok)
      expect(data['state']).to eq('archived')
      expect(read.reload.state).to eq('archived')
    end

    it 'leaves the row archived when an archive lands before mark_as_read writes' do
      unread = row(state: 'queued')
      before_change { unread.archive! }

      post "/api/v1/notifications/#{unread.id}/mark_as_read", headers: headers

      expect(response).to have_http_status(:ok)
      expect(data['state']).to eq('archived')
      expect(unread.reload.state).to eq('archived')
    end

    it 'answers 404 and preserves the read state when the row has moved outside the token scope' do
      limited = token(project_scopes: { organisation => [project] })
      read = row(state: 'read', read_at: 2.hours.ago)
      before_change { read.update!(project: other_project) }

      unread!(read, limited)

      expect(response).to have_http_status(:not_found)
      expect(read.reload.state).to eq('read')
    end

    it 'marks a read row unread when nothing lands in between' do
      read = row(state: 'read', read_at: 2.hours.ago)

      unread!(read)

      expect(data['state']).to eq('queued')
    end
  end
end
