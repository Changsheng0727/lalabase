# frozen_string_literal: true

require 'rails_helper'

# What:  which Rack::Attack bucket a live load of an open conversation counts
#        in (GET timeline?after=...&live=1, conversation_live_controller): the
#        bucket of the signed-in person (conversation_live/user), not the
#        bucket of the address (requests/ip).
# Why:   every post makes each open page of the conversation ask once. Ten
#        people behind one office NAT who follow a busy conversation spent the
#        shared 300 requests per 5 minutes of their address on that alone, and
#        then every request of the office answered 429, the ticket list
#        included (the avatar incident of 2026-09-08 was the same throttle).
# How:   the discriminators themselves, on requests built like the browser's;
#        and, further down, real requests through the whole middleware stack
#        with Rack::Attack switched on, because a double for env['warden']
#        cannot do what Warden does to a session that has ended: throw.
RSpec.describe 'The throttle buckets of a live load of a conversation', type: :request do
  let(:person) { instance_double(User, id: 'user-1') }
  let(:path) { '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/timeline' }

  # Path and query as the server hands them over: MockRequest would read a
  # padded `//org` as a host and refuse a stray per cent sign.
  def request_to(address, method: 'GET', signed_in: true)
    path_info, query = address.split('?', 2)
    env = Rack::MockRequest.env_for('/', method: method, 'REMOTE_ADDR' => '192.168.0.1')
    env.merge!('PATH_INFO' => path_info, 'QUERY_STRING' => query.to_s)
    env['warden'] = instance_double(Warden::Proxy, user: signed_in ? person : nil)
    Rack::Attack::Request.new(env)
  end

  def bucket(name, request) = Rack::Attack.throttles.fetch(name).block.call(request)

  it 'counts a live load of a signed-in person in their own bucket and not in the address bucket' do
    request = request_to("#{path}?after=4&live=1")

    expect(bucket('conversation_live/user', request)).to eq('user-1')
    expect(bucket('requests/ip', request)).to be_nil
  end

  it 'gives the bucket of a person the same numbers as the bucket of an address' do
    throttle = Rack::Attack.throttles.fetch('conversation_live/user')
    by_address = Rack::Attack.throttles.fetch('requests/ip')

    expect([throttle.limit, throttle.period]).to eq([by_address.limit, by_address.period])
  end

  it 'keeps every other request in the address bucket' do
    aggregate_failures do
      { 'a click on "load new"' => request_to("#{path}?after=4"),
        'a load without a session' => request_to("#{path}?after=4&live=1", signed_in: false),
        'another value of live' => request_to("#{path}?after=4&live=10"),
        'a longer name' => request_to("#{path}?after=4&alive=1"),
        'a write to the path' => request_to("#{path}?live=1", method: 'POST'),
        'another page' => request_to('/org/nord/conversations?live=1') }.each do |what, request|
        expect(bucket('conversation_live/user', request)).to be_nil, what
        expect(bucket('requests/ip', request)).to eq('192.168.0.1'), what
      end
    end
  end

  it 'knows the path with a format and with padded slashes, as the router does' do
    aggregate_failures do
      ["#{path}.turbo_stream?live=1&after=4", "/#{path}/?live=1", "#{path}?live=1"].each do |address|
        expect(bucket('conversation_live/user', request_to(address))).to eq('user-1'), address
      end
    end
  end

  it 'reads a query Rack cannot decode as text, without raising' do
    request = request_to("#{path}?after=%&live=1")

    expect { bucket('conversation_live/user', request) }.not_to raise_error
    expect(bucket('conversation_live/user', request)).to eq('user-1')
    expect { bucket('requests/ip', request) }.not_to raise_error
  end

  # In the public demo every visitor signs in as the same person
  # (Lalabase::Demo): one bucket per person would be one bucket for all of
  # them, and 300 live loads of one visitor would answer every other visitor's
  # page with 429. There a live load counts by address, like any request.
  it 'counts a live load by address in the public demo, where every visitor is one person' do
    allow(Lalabase::Demo).to receive(:enabled?).and_return(true)
    request = request_to("#{path}?after=4&live=1")

    expect(bucket('conversation_live/user', request)).to be_nil
    expect(bucket('requests/ip', request)).to eq('192.168.0.1')
  end

  # Loading the user is the first thing that touches the session, and the
  # bucket does it before any controller: it says first that the page asked,
  # not the person, so Devise does not count the load as their activity.
  it 'marks a live load as no activity of the person before it loads them, and no other request' do
    live = request_to("#{path}?after=4&live=1")
    click = request_to("#{path}?after=4")
    [live, click].each { |request| bucket('conversation_live/user', request) }

    expect(live.env['devise.skip_trackable']).to be(true)
    expect(click.env).not_to have_key('devise.skip_trackable')
  end

  # Warden ends a session by throwing :warden from the hook that loads the
  # user: Devise's timeout, and the session version after a sign-out elsewhere
  # (config/initializers/session_version.rb). Until 2026-11-30 the buckets
  # loaded the user bare, the throw unwound past Rack::Attack to
  # Warden::Manager, and the request was counted in NO bucket, requests/ip
  # (defined last) included: the cookie of an ended session could be replayed
  # against these paths without a limit.
  describe 'through the middleware stack, with Rack::Attack switched on', :conversations_on do
    include ActiveSupport::Testing::TimeHelpers

    let(:organisation) { create(:organisation) }
    let(:role) { ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) } }
    let(:ada) { member }
    let(:ben) { member }
    let(:conversation) do
      ActsAsTenant.with_tenant(organisation) do
        Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                       params: { title: 'Budget', body: 'Guten Morgen', recipient_ids: [ben.id] }).resource
      end
    end
    let(:live_path) { timeline_organisation_conversation_path(organisation, conversation, after: 1, live: 1) }
    # What the page sends (conversation_live_controller).
    let(:live_headers) { { 'Accept' => 'text/vnd.turbo-stream.html', 'X-Requested-With' => 'XMLHttpRequest' } }

    around do |example|
      enabled_was = Rack::Attack.enabled
      store_was = Rack::Attack.cache.store
      Rack::Attack.enabled = true
      Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
      # One clock for the buckets (they count per period) and for the session.
      freeze_time { example.run }
      Prosopite.resume
      Rack::Attack.cache.store = store_was
      Rack::Attack.enabled = enabled_was
    end

    before do
      Prosopite.pause
      conversation
      sign_in ben
      get organisation_conversation_path(organisation, conversation)
      expect(response).to have_http_status(:ok)
    end

    after { ActsAsTenant.current_tenant = nil }

    def member
      user = create(:user)
      ActsAsTenant.with_tenant(organisation) { create(:membership, user: user, organisation: organisation, role: role, active: true) }
      user
    end

    # What the buckets counted for the request just sent.
    def counted = request.env.fetch('rack.attack.throttle_data', {})

    def expires_at
      get session_touch_path(check: 1), headers: { 'Accept' => 'application/json' }
      response.parsed_body.fetch('expires_at')
    end

    it 'counts a live load in the bucket of the person' do
      get live_path, headers: live_headers

      expect(response).to have_http_status(:ok)
      expect(counted.fetch('conversation_live/user')).to include(discriminator: ben.id, count: 1)
      expect(counted).not_to have_key('requests/ip')
    end

    it 'counts the live load of a session that timed out by address, and answers it as signed out' do
      travel ben.timeout_in + 1.minute
      get live_path, headers: live_headers

      expect(response).to have_http_status(:unauthorized)
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1', count: 1)
      expect(counted).not_to have_key('conversation_live/user')

      get live_path, headers: live_headers
      expect(counted.fetch('requests/ip')).to include(count: 2)
    end

    it 'counts the live load of a session that was signed out elsewhere by address' do
      ben.increment!(:session_version)
      get live_path, headers: live_headers

      expect(response).to have_http_status(:unauthorized)
      # The second request of this address in the period: the page was the first.
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1', count: 2)
      expect(counted).not_to have_key('conversation_live/user')
    end

    # The two older buckets of a person load the user the same way.
    it 'counts an upload and a participant detection of an ended session by address as well' do
      travel ben.timeout_in + 1.minute
      post '/rails/active_storage/direct_uploads', params: '{}', headers: { 'Content-Type' => 'application/json' }

      expect(counted.fetch('direct_uploads/user')).to include(discriminator: '127.0.0.1', count: 1)
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1', count: 1)

      sign_in ben
      get organisation_conversation_path(organisation, conversation)
      travel ben.timeout_in + 1.minute
      post "/org/#{organisation.id}/projects/#{SecureRandom.uuid}/meetings/detect_participants"

      expect(counted.fetch('meetings/detect_participants/user')).to include(discriminator: '127.0.0.1', count: 1)
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1')
    end

    # The page asks, not the person: colleagues who write every twenty minutes
    # would otherwise keep an abandoned page signed in for good, and the
    # dialog that warns of the timeout would never come.
    it 'leaves the session and the presence where the last request of the person left them' do
      before_live = expires_at
      seen = ben.reload.last_seen_at

      travel 20.minutes
      get live_path, headers: live_headers
      expect(response).to have_http_status(:ok)

      expect(expires_at).to eq(before_live)
      expect(ben.reload.last_seen_at).to eq(seen)

      # And the session ends when it would have ended without the page.
      travel ben.timeout_in - 20.minutes + 1.second
      get live_path, headers: live_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it 'still counts a click on "load new" as the person being there' do
      before_click = expires_at

      travel 20.minutes
      get timeline_organisation_conversation_path(organisation, conversation, after: 1),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
      expect(response).to have_http_status(:ok)

      expect(Time.zone.parse(expires_at)).to be > Time.zone.parse(before_click)
    end
  end
end
