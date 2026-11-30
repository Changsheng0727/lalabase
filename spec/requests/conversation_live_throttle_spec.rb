# frozen_string_literal: true

require 'rails_helper'

# What:  which Rack::Attack bucket the requests count in that an open
#        conversation sends by itself: the live load (GET
#        timeline?after=...&live=1, conversation_live_controller) and the read
#        of a post such a load drew (PATCH read?live=1,
#        conversation_read_controller). Both count in the bucket of the
#        signed-in person (conversation_live/user), not in the bucket of the
#        address (requests/ip), and neither keeps a session alive.
# Why:   every post makes each open page of the conversation ask once, and
#        book one read once the post stood on screen. Ten people behind one
#        office NAT who follow a busy conversation spent the shared 300
#        requests per 5 minutes of their address on that alone, and then every
#        request of the office answered 429, the ticket list included (the
#        avatar incident of 2026-09-08 was the same throttle). Until
#        2026-11-30 only the load had moved to the person's bucket, and the
#        read still counted as the person being there: a page nobody sat at
#        stayed signed in for as long as others wrote.
# How:   the discriminators themselves, on requests built like the browser's;
#        and, further down, real requests through the whole middleware stack
#        with Rack::Attack switched on, because a double for env['warden']
#        cannot do what Warden does to a session that has ended: throw.
RSpec.describe 'The throttle buckets of a live load of a conversation', :ci_guard, type: :request do
  let(:person) { instance_double(User, id: 'user-1') }
  let(:path) { '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/timeline' }
  let(:read_path) { '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/read' }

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

  # The read of a post that arrived by itself is the page's as well: one per
  # post and open page, like the load that drew it.
  it 'counts the read of a post that arrived by itself in the bucket of the person too' do
    request = request_to("#{read_path}?live=1", method: 'PATCH')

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
        'a read of what the reader opened or asked for' => request_to(read_path, method: 'PATCH'),
        'a read without a session' => request_to("#{read_path}?live=1", method: 'PATCH', signed_in: false),
        'a read with another value of live' => request_to("#{read_path}?live=0", method: 'PATCH'),
        'a load of the read path' => request_to("#{read_path}?live=1"),
        'a post to the read path' => request_to("#{read_path}?live=1", method: 'POST'),
        'a reply' => request_to('/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/posts?live=1', method: 'POST'),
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
      ["#{read_path}.turbo_stream?live=1", "/#{read_path}/?live=1"].each do |address|
        expect(bucket('conversation_live/user', request_to(address, method: 'PATCH'))).to eq('user-1'), address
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

    [request_to("#{path}?after=4&live=1"), request_to("#{read_path}?live=1", method: 'PATCH')].each do |request|
      expect(bucket('conversation_live/user', request)).to be_nil
      expect(bucket('requests/ip', request)).to eq('192.168.0.1')
    end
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

  it 'marks the read of a post that arrived by itself the same way, and no other read' do
    arrived = request_to("#{read_path}?live=1", method: 'PATCH')
    opened = request_to(read_path, method: 'PATCH')
    [arrived, opened].each { |request| bucket('conversation_live/user', request) }

    expect(arrived.env['devise.skip_trackable']).to be(true)
    expect(opened.env).not_to have_key('devise.skip_trackable')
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
    let(:shown) { ActsAsTenant.with_tenant(organisation) { conversation.conversation_posts.in_order.last } }
    # What the page sends by itself (conversation_live_controller for the load,
    # conversation_read_controller for the read): a script, Turbo streams.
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

    # The bucket catches the throw that ends the session, and the hook has
    # signed the session out by then: the application found no user and
    # answered the generic "unauthenticated", so until 2026-11-30 a session
    # that timed out no longer said so. Lalabase::SessionEndAfterCount throws
    # it again once the request is counted.
    it 'answers a session that timed out with the timeout, after the buckets counted it' do
      travel ben.timeout_in + 1.minute
      get live_path, headers: live_headers

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include(I18n.t('devise.failure.timeout'))
      expect(response.body).not_to include(I18n.t('devise.failure.unauthenticated'))
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1', count: 1)
    end

    it 'answers an upload of a session that timed out with the timeout as well' do
      travel ben.timeout_in + 1.minute
      script = { 'Content-Type' => 'application/json', 'X-Requested-With' => 'XMLHttpRequest' }
      post '/rails/active_storage/direct_uploads', params: '{}', headers: script

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include(I18n.t('devise.failure.timeout'))
      expect(counted.fetch('direct_uploads/user')).to include(discriminator: '127.0.0.1', count: 1)
    end

    it 'answers a session that was signed out elsewhere as the hook says, unauthenticated' do
      ben.increment!(:session_version)
      get live_path, headers: live_headers

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include(I18n.t('devise.failure.unauthenticated'))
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

    # The other half of what a page does by itself: a post a live load drew
    # stands on screen, and the page books the read. Ten people behind one
    # address who follow a busy conversation sent one of these per post each,
    # into the bucket of their address.
    it 'counts the read of a post that arrived by itself in the bucket of the person' do
      patch read_organisation_conversation_path(organisation, conversation, live: 1),
            params: { up_to: shown.id }, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      expect(counted.fetch('conversation_live/user')).to include(discriminator: ben.id, count: 1)
      expect(counted).not_to have_key('requests/ip')
    end

    it 'counts a live load and the read that follows it in one bucket' do
      get live_path, headers: live_headers
      patch read_organisation_conversation_path(organisation, conversation, live: 1),
            params: { up_to: shown.id }, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(counted.fetch('conversation_live/user')).to include(discriminator: ben.id, count: 2)
    end

    # Colleagues write every twenty minutes, each message arrives in view on
    # a page nobody sits at, and the page books the read: until 2026-11-30
    # that read was an ordinary request, the session never ended and the
    # person showed as being there.
    it 'leaves the session and the presence alone for the read of a post that arrived by itself' do
      before_read = expires_at
      seen = ben.reload.last_seen_at

      travel 20.minutes
      patch read_organisation_conversation_path(organisation, conversation, live: 1),
            params: { up_to: shown.id }, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
      expect(response).to have_http_status(:ok)
      # The read itself is booked: the page did show the post.
      expect(ActsAsTenant.with_tenant(organisation) { conversation.reload.read_position_of(ben) }).to eq(shown.position)

      expect(expires_at).to eq(before_read)
      expect(ben.reload.last_seen_at).to eq(seen)

      # And the session ends when it would have ended without the page.
      travel ben.timeout_in - 20.minutes + 1.second
      patch read_organisation_conversation_path(organisation, conversation, live: 1),
            params: { up_to: shown.id }, headers: live_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it 'still counts the read of a page the person opened as the person being there' do
      before_read = expires_at

      travel 20.minutes
      patch read_organisation_conversation_path(organisation, conversation),
            params: { up_to: shown.id }, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
      expect(response).to have_http_status(:ok)

      expect(Time.zone.parse(expires_at)).to be > Time.zone.parse(before_read)
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1')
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
