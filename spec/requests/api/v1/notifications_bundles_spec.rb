# frozen_string_literal: true

require 'rails_helper'

# What:  bundle=subject on the token inbox (API 1.22.0, capability
#        notifications.bundles). GET /api/v1/notifications then answers one row
#        per subject, the list the web inbox shows: the row is the subject's
#        newest event and carries `bundle` (total, unread, arrived_at), the
#        bundles come by their newest arrival, and meta.total counts bundles.
#        On mark_as_read, archive and mark_as_unread the row stands for its
#        subject, and the answer says what the write found and left.
# Why:   a client that draws one row per ticket cannot bundle the rows it has
#        loaded: a ticket's rows lie on several pages, so its counts would be
#        those of the pages read, and "read" would leave the rows it never
#        loaded unread. The counts, the pages and the writes have to be the
#        server's, by the web's own rule (Notifications::SubjectBundle). And a
#        client that does not send the parameter must read what it read before.
RSpec.describe 'API V1 notifications bundles', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { in_org { create(:project, organisation: organisation) } }
  let(:fence) { in_org { create(:ticket, project: project, organisation: organisation, creator: user, title: 'Zaun streichen') } }
  let(:gate) { in_org { create(:ticket, project: project, organisation: organisation, creator: user, title: 'Tor richten') } }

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

  # A row about `ticket` whose event happened and arrived `ago` before now.
  def row(ticket, ago:, state: 'queued', arrived: nil, **attributes)
    at = ago.ago.change(usec: 0)
    in_org do
      create(:notification, recipient: user, organisation: organisation, notifiable: ticket, project: project,
                            state: state, read_at: state == 'queued' ? nil : at, happened_at: at, first_event_at: at,
                            last_event_at: arrived ? arrived.ago.change(usec: 0) : at, **attributes)
    end
  end

  def list(pat = write_token, **query)
    get '/api/v1/notifications', params: { status: 'all', bundle: 'subject' }.merge(query), headers: headers(pat)
  end

  def act(action, notification, pat = write_token, key: nil, **params)
    post "/api/v1/notifications/#{notification.id}/#{action}", params: params, headers: headers(pat, key: key)
  end

  def data = response.parsed_body['data']
  def meta = response.parsed_body['meta']
  def ids = data.pluck('id')
  def bundle_of(notification) = data.find { |entry| entry['id'] == notification.id }&.fetch('bundle')

  # The states as the database holds them now, in one statement.
  def states_of(*rows)
    states = ActsAsTenant.without_tenant { Notification.where(id: rows.map(&:id)).pluck(:id, :state).to_h }
    rows.map { |notification| states.fetch(notification.id) }
  end

  describe 'the list' do
    let!(:fence_old) { row(fence, ago: 3.hours, state: 'read') }
    let!(:fence_mid) { row(fence, ago: 2.hours) }
    let!(:fence_new) { row(fence, ago: 1.hour) }
    let!(:gate_row) { row(gate, ago: 90.minutes) }

    it 'answers one row per subject, the newest event of each, with the counts of its bundle' do
      list

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([fence_new.id, gate_row.id])
      expect(bundle_of(fence_new)).to eq('total' => 3, 'unread' => 2, 'arrived_at' => fence_new.last_event_at.iso8601,
                                         'quiet' => false)
      expect(bundle_of(gate_row)).to eq('total' => 1, 'unread' => 1, 'arrived_at' => gate_row.last_event_at.iso8601,
                                        'quiet' => false)
      expect(data.first).to include('read' => false, 'ticket' => include('id' => fence.id, 'title' => 'Zaun streichen'))
    end

    it 'counts bundles in total and notifications in the unread numbers' do
      list

      expect(meta).to include('total' => 2, 'unread_total' => 3)
      expect(meta['by_organisation']).to eq([{ 'id' => organisation.id, 'name' => organisation.name, 'unread' => 3 }])
    end

    it 'answers the same rows one by one, without `bundle`, when the parameter is not sent' do
      get '/api/v1/notifications', params: { status: 'all' }, headers: headers
      plain = response.parsed_body

      expect(plain['data'].pluck('id')).to eq([fence_new.id, gate_row.id, fence_mid.id, fence_old.id])
      expect(plain['meta']['total']).to eq(4)
      expect(plain['data']).to all(satisfy { |entry| !entry.key?('bundle') })

      # Several requests of one example: the same statements again are no N+1.
      Prosopite.pause do
        ['none', ' NONE ', ''].each do |value|
          get '/api/v1/notifications', params: { status: 'all', bundle: value }, headers: headers
          expect(response.parsed_body).to eq(plain), "bundle=#{value.inspect}"
        end
      end
    end

    it 'puts a bundle where its newest arrival stands, though an older arrival speaks for it' do
      # Written late: the event happened four hours ago and reached the inbox just now.
      late = row(gate, ago: 4.hours, arrived: 1.minute)

      list

      expect(ids).to eq([gate_row.id, fence_new.id])
      expect(bundle_of(gate_row)).to eq('total' => 2, 'unread' => 2, 'arrived_at' => late.last_event_at.iso8601,
                                        'quiet' => false)
      expect(data.first['last_event_at']).to eq(gate_row.happened_at.iso8601)
    end

    it 'makes a bundle of the rows the status lets through' do
      list(status: 'unread')
      expect(ids).to eq([fence_new.id, gate_row.id])
      expect(bundle_of(fence_new)).to include('total' => 2, 'unread' => 2)
      expect(meta).to include('total' => 2, 'unread_total' => 3)

      list(status: 'read')
      expect(ids).to eq([fence_old.id])
      expect(bundle_of(fence_old)).to include('total' => 1, 'unread' => 0)
      expect(meta).to include('total' => 1, 'unread_total' => 3)
    end

    it 'makes a bundle of the rows the filters let through' do
      in_org { fence_mid.update_columns(event_type: 'ticket_commented') }

      list(kinds: ['comment'])
      expect(ids).to eq([fence_mid.id])
      expect(bundle_of(fence_mid)).to include('total' => 1, 'unread' => 1)
      expect(meta).to include('total' => 1, 'unread_total' => 1)

      list(q: 'Zaun')
      expect(ids).to eq([fence_new.id])
      expect(bundle_of(fence_new)).to include('total' => 3, 'unread' => 2)
      expect(meta).to include('total' => 1, 'unread_total' => 2)
    end

    it 'pages by bundles: every subject stands on one page, once' do
      list(per_page: 1)
      expect(ids).to eq([fence_new.id])
      expect(meta).to include('page' => 1, 'per_page' => 1, 'total' => 2)

      list(per_page: 1, page: 2)
      expect(ids).to eq([gate_row.id])

      list(per_page: 1, page: 3)
      expect(data).to eq([])
      expect(meta['total']).to eq(2)
    end

    it "counts neither another person's rows about the subject nor the owner's e-mail rows" do
      stranger = create(:user)
      in_org do
        create(:notification, recipient: stranger, organisation: organisation, notifiable: fence, project: project)
      end
      row(fence, ago: 1.minute, channel: 'email')

      list

      expect(ids).to eq([fence_new.id, gate_row.id])
      expect(bundle_of(fence_new)).to include('total' => 3, 'unread' => 2)
    end

    it 'lists the bundles of the projects the token links only' do
      other_project = in_org { create(:project, organisation: organisation) }
      make_token_owner_a_member(user, organisation, projects: [other_project])
      elsewhere = in_org { create(:ticket, project: other_project, organisation: organisation, creator: user) }
      in_org { create(:notification, recipient: user, organisation: organisation, notifiable: elsewhere, project: other_project) }

      list(token(project_scopes: { organisation => [project] }))
      expect(ids).to eq([fence_new.id, gate_row.id])

      list
      expect(meta['total']).to eq(3)
    end

    it 'answers an empty list without bundles' do
      list(q: 'Kein Treffer')

      expect(data).to eq([])
      expect(meta).to include('total' => 0)
    end

    describe 'refusals, each beside the answer it refuses' do
      def refused_as_invalid
        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body).to include('error' => 'bad_request', 'code' => 'invalid_input')
      end

      it 'refuses a value it does not know and a list of values; `subject` answers' do
        list(bundle: 'ticket')
        refused_as_invalid
        expect(response.parsed_body['message']).to include('none, subject')

        list(bundle: ['subject'])
        refused_as_invalid

        list(bundle: ' Subject ')
        expect(response).to have_http_status(:ok)
        expect(meta['total']).to eq(2)
      end

      it 'refuses a cursor beside it; each of the two alone answers' do
        cursor = 1.day.ago.iso8601

        list(since: cursor)
        refused_as_invalid
        list(arrived_since: cursor)
        refused_as_invalid

        list
        expect(response).to have_http_status(:ok)
        get '/api/v1/notifications', params: { status: 'all', arrived_since: cursor }, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body['meta']['total']).to eq(4)
      end
    end
  end

  describe 'a row action with bundle=subject' do
    let!(:fence_old) { row(fence, ago: 3.hours, state: 'read') }
    let!(:fence_mid) { row(fence, ago: 2.hours) }
    let!(:fence_new) { row(fence, ago: 1.hour) }
    let!(:gate_row) { row(gate, ago: 90.minutes) }

    it 'reads every notification about the subject and says what it found and left' do
      act(:mark_as_read, fence_new, bundle: 'subject')

      expect(response).to have_http_status(:ok)
      expect(data).to eq('id' => fence_new.id, 'state' => 'read', 'read_at' => fence_new.reload.read_at.iso8601,
                         'bundle' => { 'total' => 3, 'unread' => 0, 'unread_before' => 2 })
      expect(states_of(fence_old, fence_mid, fence_new)).to eq(%w[read read read])
      expect(fence_mid.reload.read_at).to be_present
      expect(gate_row.reload.state).to eq('queued')
    end

    it 'reads the bundle whichever of its rows is named' do
      act(:mark_as_read, fence_old, bundle: 'subject')

      expect(data['bundle']).to eq('total' => 3, 'unread' => 0, 'unread_before' => 2)
      expect(states_of(fence_mid, fence_new)).to eq(%w[read read])
    end

    it 'reads only the named row without the parameter, and answers as before' do
      act(:mark_as_read, fence_new)

      expect(data).to eq('id' => fence_new.id, 'state' => 'read', 'read_at' => fence_new.reload.read_at.iso8601)
      expect(fence_mid.reload.state).to eq('queued')

      act(:mark_as_read, fence_mid, bundle: 'none')
      expect(data.keys).to eq(%w[id state read_at])
    end

    it 'archives every notification about the subject, which then leaves the list' do
      act(:archive, fence_mid, bundle: 'subject')

      expect(response).to have_http_status(:ok)
      expect(data).to eq('id' => fence_mid.id, 'state' => 'archived',
                         'bundle' => { 'total' => 0, 'unread' => 0, 'unread_before' => 2 })
      expect(states_of(fence_old, fence_mid, fence_new)).to eq(%w[archived archived archived])
      expect(gate_row.reload.state).to eq('queued')

      list
      expect(ids).to eq([gate_row.id])
      expect(meta).to include('total' => 1, 'unread_total' => 1)
    end

    it 'leaves an archived member archived and its time as it was when the bundle is read or archived again' do
      archived_at = 5.hours.ago.change(usec: 0)
      gone = row(fence, ago: 6.hours, state: 'archived', archived_at: archived_at)

      act(:mark_as_read, fence_new, bundle: 'subject')
      expect(data['bundle']).to eq('total' => 3, 'unread' => 0, 'unread_before' => 2)
      expect(gone.reload).to have_attributes(state: 'archived', archived_at: archived_at)

      act(:archive, fence_new, bundle: 'subject')
      expect(gone.reload).to have_attributes(state: 'archived', archived_at: archived_at)
    end

    it 'brings only the named row back to unread' do
      act(:mark_as_read, fence_new, bundle: 'subject')

      act(:mark_as_unread, fence_new, bundle: 'subject')

      expect(data).to eq('id' => fence_new.id, 'state' => 'queued', 'read_at' => nil,
                         'bundle' => { 'total' => 3, 'unread' => 1, 'unread_before' => 0 })
      expect(states_of(fence_old, fence_mid, fence_new)).to eq(%w[read read queued])
    end

    it "takes neither another person's rows about the subject nor the owner's e-mail rows along" do
      stranger = create(:user)
      foreign = in_org do
        create(:notification, recipient: stranger, organisation: organisation, notifiable: fence, project: project)
      end
      email = row(fence, ago: 1.minute, channel: 'email')

      act(:archive, fence_new, bundle: 'subject')

      expect(data['bundle']).to eq('total' => 0, 'unread' => 0, 'unread_before' => 2)
      expect(states_of(foreign, email)).to eq(%w[queued queued])
    end

    it 'refuses a value it does not know and writes nothing; `subject` writes' do
      act(:mark_as_read, fence_new, bundle: 'all')
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to include('error' => 'bad_request', 'code' => 'invalid_input')
      expect(states_of(fence_mid, fence_new)).to eq(%w[queued queued])

      act(:mark_as_read, fence_new, bundle: 'subject')
      expect(response).to have_http_status(:ok)
    end

    it "answers another person's row and a missing one alike with 404 and writes nothing; the own row answers" do
      stranger = create(:user)
      foreign = in_org do
        create(:notification, recipient: stranger, organisation: organisation, notifiable: fence, project: project)
      end

      act(:mark_as_read, foreign, bundle: 'subject')
      expect(response).to have_http_status(:not_found)
      foreign_body = response.body
      post "/api/v1/notifications/#{SecureRandom.uuid}/mark_as_read", params: { bundle: 'subject' }, headers: headers
      expect(response).to have_http_status(:not_found)
      expect(response.body).to eq(foreign_body)
      post '/api/v1/notifications/not-a-uuid/mark_as_read', params: { bundle: 'subject' }, headers: headers
      expect(response).to have_http_status(:not_found)
      expect(states_of(foreign, fence_mid, fence_new)).to eq(%w[queued queued queued])

      act(:mark_as_read, fence_new, bundle: 'subject')
      expect(response).to have_http_status(:ok)
    end

    it 'refuses a read-only token with 403 read_only and writes nothing; a write token reads the bundle' do
      act(:mark_as_read, fence_new, token(read_only: true), bundle: 'subject')
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq('error' => 'forbidden', 'code' => 'read_only')
      expect(states_of(fence_mid, fence_new)).to eq(%w[queued queued])

      act(:mark_as_read, fence_new, bundle: 'subject')
      expect(states_of(fence_mid, fence_new)).to eq(%w[read read])
    end

    it 'replays the first answer for the same key, and a notification that came since stays unread' do
      key = SecureRandom.uuid
      act(:mark_as_read, fence_new, key: key, bundle: 'subject')
      first = response.body
      later = row(fence, ago: 1.minute)

      act(:mark_as_read, fence_new, key: key, bundle: 'subject')

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(first)
      expect(later.reload.state).to eq('queued')
    end

    it 'takes the same key without the parameter as another request' do
      key = SecureRandom.uuid
      act(:mark_as_read, fence_new, key: key, bundle: 'subject')

      act(:mark_as_read, fence_new, key: key)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to eq('idempotency_key_reused')
    end
  end
end
