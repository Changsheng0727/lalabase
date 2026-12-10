# frozen_string_literal: true

require 'rails_helper'

# What: PUT, GET and DELETE /api/v1/push_subscription (API 1.26.0), the Web Push
#   address where the client of the calling token hears about new notifications,
#   and the field `push` on GET /api/v1/me.
# Why: the core posts to the address a client names, so the address is checked
#   (https, a listed host, no user part, no query, a public host) before it is
#   stored. One token has one subscription and one address belongs to one
#   subscription: a device signed in under another token takes its address
#   along, and whoever used the device before gets nothing more on it. The
#   address names the device, so no answer and no log line repeats it.
#   Every refusal below has its success in the same block.
RSpec.describe 'Push subscription (PUT, GET, DELETE /api/v1/push_subscription)', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:path) { '/api/v1/push_subscription' }
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user, email: 'person@example.com') }
  let(:other_user) { create(:user, email: 'other.person@example.com') }

  before do
    ActsAsTenant.with_tenant(organisation) do
      [user, other_user].each do |member|
        create(:membership, user: member, organisation: organisation, role: create(:role, organisation: organisation),
                            active: true)
      end
    end
    allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['push.example.com'])
  end

  # A token with its plaintext, as the sign-in door or the token page hands it out.
  def issue(*traits, owner: user, **attributes)
    token = build(:personal_access_token, *traits, user: owner, **attributes)
    token.token_hash = nil
    token.token_prefix = nil
    token.generate_token!
    token
  end

  let(:device) { issue(:app_session, name: 'Phone') }
  let(:other_device) { issue(:app_session, owner: other_user, name: 'Phone') }
  let(:personal) { issue(organisations: [organisation], read_only: false, name: 'Terminal') }
  let(:read_only) { issue(organisations: [organisation], read_only: true, name: 'Reader') }

  # The device part is invented hex, the way a relay address carries a device token.
  def endpoint(number = 1, host: 'push.example.com')
    "https://#{host}/push/v1/apns/sandbox/#{format('%064x', number)}"
  end

  def headers_for(token, extra = {})
    { 'Authorization' => "Bearer #{token.token}", 'Content-Type' => 'application/json' }.merge(extra)
  end

  def subscribe(token, body, extra = {})
    put path, params: body.to_json, headers: headers_for(token, extra)
  end

  def read(token)
    get path, headers: headers_for(token)
  end

  def unsubscribe(token, extra = {})
    delete path, headers: headers_for(token, extra)
  end

  def json
    response.parsed_body
  end

  def expect_subscription_answer
    expect(response).to have_http_status(:ok)
    expect(json.keys).to eq(['data'])
    expect(json['data'].keys).to eq(%w[endpoint_host encrypted created_at last_delivered_at])
    expect(json['data']).to include('endpoint_host' => 'push.example.com', 'encrypted' => false,
                                    'last_delivered_at' => nil)
    expect(response.body).not_to include('/push/v1/apns/')
  end

  describe 'create, read, replace, delete (check 10)' do
    it 'creates the subscription of the token and answers the host, never the address' do
      subscribe(device, { endpoint: endpoint(1) })

      expect_subscription_answer
      subscription = PushSubscription.sole
      expect(subscription).to have_attributes(user_id: user.id, personal_access_token_id: device.id,
                                              endpoint: endpoint(1), p256dh: nil, auth_secret: nil)
      expect(json.dig('data', 'created_at')).to eq(subscription.created_at.iso8601)
    end

    it 'reads it back, and answers 404 while the token has none' do
      read(device)
      expect(response).to have_http_status(:not_found)
      expect(json).to eq('error' => 'not_found', 'code' => 'not_found')

      subscribe(device, { endpoint: endpoint(1) })
      read(device)

      expect_subscription_answer
    end

    it 'replaces the address of the token: one subscription per token' do
      subscribe(device, { endpoint: endpoint(1) })
      first_id = PushSubscription.sole.id

      subscribe(device, { endpoint: endpoint(2) })

      expect_subscription_answer
      expect(PushSubscription.where(personal_access_token_id: device.id).sole)
        .to have_attributes(endpoint: endpoint(2))
      expect(PushSubscription.where(id: first_id)).not_to exist
    end

    it 'changes nothing on a repeated PUT of the same address' do
      subscribe(device, { endpoint: endpoint(1) })
      before = PushSubscription.sole.attributes

      travel 1.minute do
        subscribe(device, { endpoint: endpoint(1) })
      end

      expect_subscription_answer
      expect(PushSubscription.sole.attributes).to eq(before)
    end

    it 'removes the subscription, and a repeated DELETE answers 200 and changes nothing' do
      subscribe(device, { endpoint: endpoint(1) })

      unsubscribe(device)
      expect(response).to have_http_status(:ok)
      expect(json).to eq('data' => { 'removed' => true })
      expect(PushSubscription.count).to eq(0)

      unsubscribe(device)
      expect(response).to have_http_status(:ok)
      expect(json).to eq('data' => { 'removed' => false })
      read(device)
      expect(response).to have_http_status(:not_found)
    end

    it 'answers DELETE without any subscription with 200' do
      unsubscribe(device)

      expect(response).to have_http_status(:ok)
      expect(json).to eq('data' => { 'removed' => false })
    end

    it "keeps each token to its own subscription: one token's DELETE leaves the other's" do
      subscribe(device, { endpoint: endpoint(1) })
      subscribe(personal, { endpoint: endpoint(2) })
      expect(PushSubscription.count).to eq(2)

      unsubscribe(personal)

      expect(PushSubscription.sole).to have_attributes(personal_access_token_id: device.id, endpoint: endpoint(1))
    end

    it 'gives an address to one subscription only: a second token of the same person takes it over' do
      subscribe(device, { endpoint: endpoint(1) })
      subscribe(personal, { endpoint: endpoint(1) })

      expect_subscription_answer
      expect(PushSubscription.sole).to have_attributes(personal_access_token_id: personal.id)
    end

    it 'replays the first answer for a repeated Idempotency-Key and refuses the key for another body' do
      subscribe(device, { endpoint: endpoint(1) }, 'Idempotency-Key' => 'push-1')
      first = response.body
      subscribe(device, { endpoint: endpoint(1) }, 'Idempotency-Key' => 'push-1')
      expect(response.body).to eq(first)

      subscribe(device, { endpoint: endpoint(2) }, 'Idempotency-Key' => 'push-1')
      expect(response).to have_http_status(:unprocessable_content)
      expect(json['code']).to eq('invalid_input')
      expect(PushSubscription.sole.endpoint).to eq(endpoint(1))

      unsubscribe(device, 'Idempotency-Key' => 'push-2')
      unsubscribe(device, 'Idempotency-Key' => 'push-2')
      expect(json).to eq('data' => { 'removed' => true })
      expect(PushSubscription.count).to eq(0)
    end
  end

  describe 'an account switch on one device (check 12)' do
    it "replaces the first person's subscription when a token of another person names the same address" do
      subscribe(device, { endpoint: endpoint(1) })

      subscribe(other_device, { endpoint: endpoint(1) })

      expect_subscription_answer
      expect(PushSubscription.where(endpoint_digest: PushSubscription.digest(endpoint(1))).sole)
        .to have_attributes(user_id: other_user.id, personal_access_token_id: other_device.id)
      read(device)
      expect(response).to have_http_status(:not_found)
    end

    it "leaves the first person's subscription when the other token names another address" do
      subscribe(device, { endpoint: endpoint(1) })

      subscribe(other_device, { endpoint: endpoint(2) })

      expect(PushSubscription.count).to eq(2)
      read(device)
      expect_subscription_answer
    end

    # Check 12, second half: what the device hears follows the subscription.
    describe 'the pushes the device gets' do
      # The jobs are read from Solid Queue, the adapter of the test environment.
      # Pinned here: a spec that switches the adapter to :test and does not put it
      # back would leave this file reading an empty queue.
      around do |example|
        previous_adapter = ActiveJob::Base.queue_adapter
        ActiveJob::Base.queue_adapter = :solid_queue
        example.run
      ensure
        ActiveJob::Base.queue_adapter = previous_adapter
      end

      def row_for(person)
        Prosopite.pause do
          ActsAsTenant.with_tenant(organisation) do
            create(:notification, recipient: person, organisation: organisation, channel: 'in_app')
          end
        end
      end

      def announce(row)
        Prosopite.pause { Notifications::PushAnnounce.call(rows: [row]) }
      end

      # The deliveries in the queue for one row, by the address they go to.
      def addresses_for(row)
        Prosopite.pause do
          SolidQueue::Job.where(class_name: 'Notifications::PushDeliveryJob').filter_map do |job|
            arguments = job.arguments['arguments'].first
            next unless arguments['notification_id'] == row.id

            PushSubscription.find_by(id: arguments['push_subscription_id'])&.endpoint
          end
        end
      end

      it "sends no row of the first person to the address once the other token took it over, and the other person's rows" do
        subscribe(device, { endpoint: endpoint(1) })
        before_switch = row_for(user)
        announce(before_switch)
        expect(addresses_for(before_switch)).to eq([endpoint(1)])

        subscribe(other_device, { endpoint: endpoint(1) })
        first_persons = row_for(user)
        other_persons = row_for(other_user)
        announce(first_persons)
        announce(other_persons)

        expect(addresses_for(first_persons)).to be_empty
        expect(addresses_for(other_persons)).to eq([endpoint(1)])
        # A delivery queued before the switch names the subscription the takeover
        # deleted: at send time it finds none and sends nothing.
        expect(addresses_for(before_switch)).to be_empty
      end
    end
  end

  describe 'refusals (check 11)' do
    def expect_invalid_input
      expect(response).to have_http_status(:unprocessable_content)
      expect(json).to include('error' => 'invalid_input', 'code' => 'invalid_input')
      expect(json['message']).to be_present
      expect(response.body).not_to include(format('%064x', 1))
      expect(PushSubscription.count).to eq(0)
    end

    def expect_accepted
      subscribe(device, { endpoint: endpoint(1) })
      expect_subscription_answer
      expect(PushSubscription.count).to eq(1)
    end

    {
      'an address without https' => "http://push.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}",
      'a host outside LALABASE_PUSH_HOSTS' => "https://elsewhere.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}",
      'the listed host on another port' => "https://push.example.com:8443/push/v1/apns/sandbox/#{format('%064x', 1)}",
      'an address with a user part' => "https://someone@push.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}",
      'an address with a user and a password' => "https://a:b@push.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}",
      'an address with a query' => "https://push.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}?x=1",
      'an address with an empty query' => "https://push.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}?",
      'an address with a fragment' => "https://push.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}#x",
      'an address that is no URL' => "https://push.example.com/a b/#{format('%064x', 1)}",
      'an address that is too long' => "https://push.example.com/#{format('%064x', 1)}#{'a' * 1024}",
      'a number' => 12_345,
      'a list' => [format('%064x', 1)],
      'an object' => { 'url' => format('%064x', 1) },
      'null' => nil
    }.each do |label, value|
      it "refuses #{label} with 422 invalid_input and accepts the valid address" do
        subscribe(device, { endpoint: value })
        expect_invalid_input

        expect_accepted
      end
    end

    it 'refuses a body without endpoint and accepts one with it' do
      subscribe(device, {})
      expect_invalid_input

      expect_accepted
    end

    it 'refuses a listed host that resolves to an inner address, in production; accepts a public one' do
      allow(Notifications::PushEndpoint).to receive(:local_hosts_allowed?).and_return(false)
      resolve_names('push.example.com' => ['10.1.2.3'])
      subscribe(device, { endpoint: endpoint(1) })
      expect_invalid_input

      resolve_names('push.example.com' => ['203.0.113.20'])
      expect_accepted
    end

    it 'accepts a listed local host in development and test only (AN6)' do
      allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['localhost:3103'])
      local = "https://localhost:3103/push/v1/apns/sandbox/#{format('%064x', 1)}"
      allow(Notifications::PushEndpoint).to receive(:local_hosts_allowed?).and_return(false)
      subscribe(device, { endpoint: local })
      expect_invalid_input

      allow(Notifications::PushEndpoint).to receive(:local_hosts_allowed?).and_call_original
      subscribe(device, { endpoint: local })
      expect(response).to have_http_status(:ok)
      expect(json.dig('data', 'endpoint_host')).to eq('localhost')
    end

    it 'refuses a read-only token with 403 read_only and lets the same person write with a writing token' do
      subscribe(read_only, { endpoint: endpoint(1) })
      expect(response).to have_http_status(:forbidden)
      expect(json).to eq('error' => 'forbidden', 'code' => 'read_only')
      unsubscribe(read_only)
      expect(json).to eq('error' => 'forbidden', 'code' => 'read_only')
      expect(PushSubscription.count).to eq(0)

      subscribe(personal, { endpoint: endpoint(1) })
      expect_subscription_answer
    end

    it 'refuses a new subscription with 403 push_disabled while the instance has push off; reading and removing still work' do
      subscribe(device, { endpoint: endpoint(1) })
      SystemSetting.set(:push_delivery_enabled, false)

      subscribe(device, { endpoint: endpoint(2) })
      expect(response).to have_http_status(:forbidden)
      expect(json).to include('error' => 'push_disabled', 'code' => 'refused', 'reason' => 'push_disabled')
      expect(json['message']).to be_present
      expect(PushSubscription.sole.endpoint).to eq(endpoint(1))
      read(device)
      expect_subscription_answer

      SystemSetting.set(:push_delivery_enabled, true)
      subscribe(device, { endpoint: endpoint(2) })
      expect_subscription_answer
      expect(PushSubscription.sole.endpoint).to eq(endpoint(2))

      SystemSetting.set(:push_delivery_enabled, false)
      unsubscribe(device)
      expect(json).to eq('data' => { 'removed' => true })
    end
  end

  # The core's rule for a body of /api/v1: a member the endpoint does not know is
  # not read. `keys` belongs to a later step (encrypted bodies) and writes nothing.
  describe 'an unknown member of the body' do
    it 'ignores keys: the same answer as without it, and no key is stored' do
      subscribe(device, { endpoint: endpoint(1), keys: { p256dh: 'BBBB', auth: 'AAAA' } })
      expect_subscription_answer
      with_keys = json['data'].except('created_at')
      expect(PushSubscription.sole).to have_attributes(p256dh: nil, auth_secret: nil)

      unsubscribe(device)
      subscribe(device, { endpoint: endpoint(1) })
      expect(json['data'].except('created_at')).to eq(with_keys)
    end
  end

  describe 'the log' do
    it 'never carries the address; the request is logged with the address filtered' do
      io = StringIO.new
      capture = ActiveSupport::Logger.new(io)
      capture.level = :debug
      Rails.logger.broadcast_to(capture)
      begin
        subscribe(device, { endpoint: endpoint(7) })
        read(device)
        unsubscribe(device)
      ensure
        Rails.logger.stop_broadcasting_to(capture)
      end

      expect(response).to have_http_status(:ok)
      expect(io.string).to include('PushSubscriptionsController#update', '[FILTERED]')
      expect(io.string).not_to include(format('%064x', 7))
    end
  end

  describe 'GET /api/v1/me (check 13)' do
    def me(token)
      get '/api/v1/me', headers: headers_for(token)
      json['data']
    end

    it 'names API 1.26.0 or later, the three capabilities and push with enabled and hosts' do
      data = me(device)

      expect(Gem::Version.new(data['api_version'])).to be >= Gem::Version.new('1.26.0')
      expect(data['capabilities']).to include('push_subscription.show', 'push_subscription.update',
                                              'push_subscription.destroy')
      expect(data['push']).to eq('enabled' => true, 'hosts' => ['push.example.com'])
    end

    it 'says enabled false while the instance has push off, and true again once it is on' do
      SystemSetting.set(:push_delivery_enabled, false)
      expect(me(device)['push']).to eq('enabled' => false, 'hosts' => ['push.example.com'])

      SystemSetting.set(:push_delivery_enabled, true)
      expect(me(device)['push']).to eq('enabled' => true, 'hosts' => ['push.example.com'])
    end

    # The rule of the capabilities (E9): the same list for every token, the
    # write right is token.read_only. A client offers push only where it may write.
    it 'gives a read-only token the same push field and says read_only' do
      read_only_data = me(read_only)
      writing_data = me(personal)

      expect(read_only_data['push']).to eq(writing_data['push'])
      expect(read_only_data['capabilities']).to eq(writing_data['capabilities'])
      expect(read_only_data.dig('token', 'read_only')).to be(true)
      expect(writing_data.dig('token', 'read_only')).to be(false)
    end
  end
end
