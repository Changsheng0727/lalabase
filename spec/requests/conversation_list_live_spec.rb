# frozen_string_literal: true

require 'rails_helper'

# What:  the answer the open list of the conversations asks for by itself
#        (GET conversations?live=1, conversation_list_live_controller): the
#        list alone, drawn through the read rule like the page; a request of
#        the page and not of the person; counted per person; and what a page
#        that may no longer ask is answered.
# Why:   the count at "Nachrichten" follows a new message by itself, the open
#        list beside it does not: no stream may carry a conversation. So the
#        list asks over HTTP when the count changes and when the tab is looked
#        at again. That request is sent without anybody sitting there. Counted
#        as the person being there it kept an abandoned page signed in for as
#        long as colleagues wrote, and counted by address a whole office spent
#        its shared budget on it (the two mistakes the live load of one
#        conversation made before, spec/requests/conversation_live_throttle_spec.rb).
# How:   real requests through the whole middleware stack with Rack::Attack
#        switched on (a double for env['warden'] cannot end a session), each
#        refusal beside the same request of somebody who gets through; and the
#        discriminators themselves on requests built like the browser's.
RSpec.describe 'The refetch of the open list of conversations', :ci_guard, :conversations_on, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:role) { in_org { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) } }
  let(:ada) { member('Ada', 'Autorin') }
  let(:ben) { member('Ben', 'Leser') }
  let(:cleo) { member('Cleo', 'Dritt') }
  # What the page sends by itself: a script that asks for markup.
  let(:script_headers) { { 'Accept' => 'text/html', 'X-Requested-With' => 'XMLHttpRequest' } }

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

  before { Prosopite.pause } # the layout's render path repeats reads that are not this page's
  after { ActsAsTenant.current_tenant = nil }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def member(first_name, last_name)
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org { create(:membership, user: user, organisation: organisation, role: role, active: true) }
    user
  end

  def start(author, recipients, title:, body: 'Guten Morgen')
    in_org do
      result = Actors::StartConversation.call(organisation: organisation, current_user: author,
                                              params: { title: title, body: body, recipient_ids: recipients.map(&:id) })
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  def list_path(**query) = organisation_conversations_path(organisation, **query)
  def live_path(**query) = list_path(**query, live: 1)
  def refetch(**query) = get(live_path(**query), headers: script_headers)
  def markup = Nokogiri::HTML5.fragment(response.body)
  # The element of the rows on a whole page, read by the parser that reads the answer.
  def list_on_page = Nokogiri::HTML5(response.body).at_css('#conversation_list')
  def row_ids(node) = node.css('[data-conversation-row]').pluck('data-conversation-row')
  # The mount of the list on a whole page: what the page hands the script that asks.
  def live_mount(doc) = doc.at_css("[data-controller~='conversation-list-live']")
  def handed_address(doc) = live_mount(doc)['data-conversation-list-live-url-value']
  def query_of(address) = Rack::Utils.parse_query(URI(address).query)

  # The answer is the list alone, one element without a layout around it, with these rows.
  def expect_list_alone(*ids)
    expect(response).to have_http_status(:ok)
    expect(markup.element_children.map { |node| node['id'] }).to eq(['conversation_list'])
    expect(row_ids(markup)).to eq(ids)
  end

  # What the buckets counted for the request just sent.
  def counted = request.env.fetch('rack.attack.throttle_data', {})

  def expires_at
    get session_touch_path(check: 1), headers: { 'Accept' => 'application/json' }
    response.parsed_body.fetch('expires_at')
  end

  describe 'the answer' do
    let!(:budget) { start(ada, [ben], title: 'Budget-Giraffe') }
    # Ben does not take part.
    let!(:secret) { start(ada, [cleo], title: 'Geheim-Okapi') }
    # Ben took part, and left.
    let!(:left) do
      start(ada, [ben, cleo], title: 'Verlassen-Zebra').tap do |conversation|
        in_org { ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all }
      end
    end

    before { sign_in ben }

    it 'is the list alone, with the rows the page shows, through the read rule' do
      get list_path
      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      expect(response.body).to include('<html').and include('id="sidebar"')
      expect(row_ids(page)).to eq([budget.id])

      refetch

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/html')
      # No layout, no sidebar, no lane, no head of the page: one element.
      expect(response.body).not_to include('<html')
      expect(response.body).not_to include('id="sidebar"')
      expect(markup.element_children.map { |node| node['id'] }).to eq(['conversation_list'])
      expect(markup.at_css('#conversation_list')['data-conversation-list-live-target']).to eq('list')
      expect(markup.css('turbo-frame, .people-head, [data-conversation-new]')).to be_empty
      # The conversation the reader takes part in is a row; the one they never
      # read and the one they left are not, and neither is named.
      expect(row_ids(markup)).to eq([budget.id])
      expect(markup.at_css("#conversation_row_#{budget.id}").text).to include('Budget-Giraffe')
      expect(response.body).not_to include('Geheim-Okapi')
      expect(response.body).not_to include('Verlassen-Zebra')
    end

    # One partial draws the element for the page and for the answer, from the
    # same address: what the script swaps in is what a reload would draw there.
    it 'is the element the page draws, with page links that lead to the page' do
      # A minute later on the frozen clock: the newer conversation leads the list. With one
      # instant for both, the order would fall to their ids, which are random.
      travel 1.minute
      start(ada, [ben], title: 'Zweite Sache')

      get list_path(items: 1)
      on_page = list_on_page
      expect(on_page.css('[data-conversation-row]').size).to eq(1)
      expect(on_page.css('nav a').pluck('href')).to eq([list_path(items: 1, page: 2)])

      refetch(items: 1)

      expect(response).to have_http_status(:ok)
      expect(markup.at_css('#conversation_list').to_html).to eq(on_page.to_html)
      expect(response.body).not_to include('live=1')

      # The page of the list the address names.
      get list_path(items: 1, page: 2)
      second_page = list_on_page
      refetch(items: 1, page: 2)

      expect(row_ids(markup)).to eq(row_ids(second_page)).and eq([budget.id])
      expect(markup.at_css('#conversation_list').to_html).to eq(second_page.to_html)
      expect(markup.css('nav a').pluck('href')).to eq([list_path(items: 1, page: 1)])
    end

    # The open row is marked by its own opener (list-row), from the address of
    # the page, when it connects after the swap. The answer marks none: it is
    # drawn for an address the page was loaded with, and the reader may have
    # shut the lane or opened another row since.
    it 'marks no row, and gives every row the opener that marks it from the address' do
      get list_path(conversation: budget.id)
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).css("#conversation_row_#{budget.id} a.selected-row").size).to eq(1)

      refetch(conversation: budget.id)

      expect(response).to have_http_status(:ok)
      expect(row_ids(markup)).to eq([budget.id])
      expect(markup.css('.selected-row')).to be_empty
      opener = markup.at_css("#conversation_row_#{budget.id} a")
      expect(opener['data-controller']).to eq('list-row')
      expect(opener['data-list-row-param-value']).to eq(ConversationsHelper::LIST_LANE_PARAM)
      expect(opener['data-list-row-id-value']).to eq(budget.id)
    end

    it 'answers for the viewport of the page that asks' do
      refetch
      expect_list_alone(budget.id)
      expect(markup.at_css("#conversation_row_#{budget.id} a")['href']).to eq(list_path(conversation: budget.id))

      refetch(viewport: 'mobile')

      expect_list_alone(budget.id)
      link = markup.at_css("#conversation_row_#{budget.id} a")
      expect(link['href']).to eq(organisation_conversation_path(organisation, budget, viewport: 'mobile'))
      expect(link['data-controller']).to be_nil
    end

    # The examples above build the address of the refetch themselves. The script
    # does not: it asks the address the page wrote for it. An address that lost
    # the page of the list would draw page 1 over page 2 at the first signal,
    # and one that lost the viewport would hand a phone the rows of a desk.
    it 'is asked at the address the page hands its script: the page of the list and its size' do
      travel 1.minute
      start(ada, [ben], title: 'Zweite Sache')

      get list_path(items: 1, page: 2)
      doc = Nokogiri::HTML5(response.body)
      address = handed_address(doc)
      expect(URI(address).path).to eq(list_path)
      expect(query_of(address)).to eq('items' => '1', 'page' => '2', 'live' => '1')

      get address, headers: script_headers

      expect_list_alone(budget.id)
      expect(markup.at_css('#conversation_list').to_html).to eq(doc.at_css('#conversation_list').to_html)
      expect(markup.css('nav a').pluck('href')).to eq([list_path(items: 1, page: 1)])
    end

    it 'is asked at the address the page hands its script: the viewport' do
      get list_path(viewport: 'mobile')
      doc = Nokogiri::HTML5(response.body)
      address = handed_address(doc)
      expect(query_of(address)).to eq('viewport' => 'mobile', 'live' => '1')

      get address, headers: script_headers

      expect_list_alone(budget.id)
      link = markup.at_css("#conversation_row_#{budget.id} a")
      expect(link['href']).to eq(organisation_conversation_path(organisation, budget, viewport: 'mobile'))
      expect(link['data-controller']).to be_nil
    end

    # The list asks only when it hears another number than the one it knows, and
    # the number it knows at the start is the page's: the one "Nachrichten" shows.
    # Notifications about tickets are unread beside the conversations, and one
    # conversation has three posts folded into its row: the number is neither
    # everything the inbox counts nor a number of posts. With conversations alone
    # the two were one number, and a page that handed over the whole inbox count
    # passed (it would ask at once on every page with an unread notification).
    it 'hands its script the number of unread conversations the rows were drawn with' do
      second = start(ada, [ben], title: 'Zweite Sache')
      project = in_org { create(:project, organisation: organisation) }
      unread_ticket_rows(recipient: ben, project: project, count: 3)
      in_org { Notification.where(recipient: ben, notifiable: second).update_all(group_count: 3) }
      expect(in_org { Notification.inbox_unread(ben, organisation).count }).to eq(5)

      get list_path
      expect(live_mount(Nokogiri::HTML5(response.body))['data-conversation-list-live-messages-value']).to eq('2')

      newest = in_org { ConversationPost.where(conversation_id: second.id).in_order.last }
      in_org { Actors::MarkConversationRead.call(conversation: second, current_user: ben, up_to: newest.id) }
      get list_path
      expect(live_mount(Nokogiri::HTML5(response.body))['data-conversation-list-live-messages-value']).to eq('1')
    end

    # Somebody stands on page 2, and the list gets shorter (a participation ends):
    # the refetch asks for a page that is no longer there. It draws the last page
    # with its links, never "no conversations" beside conversations.
    it 'draws the last page for a page behind the end, as the page itself does' do
      travel 1.minute
      second = start(ada, [ben], title: 'Zweite Sache')

      refetch(items: 1, page: 3)

      expect_list_alone(budget.id)
      expect(markup.css('[data-conversation-empty]')).to be_empty
      expect(markup.css('nav a').pluck('href')).to eq([list_path(items: 1, page: 1)])

      get list_path(items: 1, page: 3)
      expect(response).to have_http_status(:ok)
      expect(row_ids(list_on_page)).to eq([budget.id])
      expect(list_on_page.css('[data-conversation-empty]')).to be_empty

      # Page 1 is still the newer conversation.
      refetch(items: 1)
      expect_list_alone(second.id)
    end

    it 'says that nothing is left, in the same element, once the reader takes part in none' do
      refetch
      expect_list_alone(budget.id)
      expect(markup.css('[data-conversation-empty]')).to be_empty

      in_org { ConversationParticipant.where(conversation_id: budget.id, user_id: ben.id).delete_all }
      refetch

      expect_list_alone
      expect(markup.css('[data-conversation-list]')).to be_empty
      expect(markup.at_css('#conversation_list [data-conversation-empty]').text)
        .to include(I18n.t('views.organisations.conversations.index.empty_title'))
      expect(response.body).not_to include('Budget-Giraffe')
    end

    # The page says which of its requests it sent by itself; the answer follows
    # the one predicate that also picks the bucket and leaves the session alone.
    it 'draws the whole page for the same address without live=1, and for another value of it' do
      refetch
      expect_list_alone(budget.id)

      [list_path, list_path(live: 0), list_path(alive: 1)].each do |address|
        get address
        expect(response).to have_http_status(:ok), address
        expect(response.body).to include('<html').and(include('id="sidebar"')), address
      end
    end
  end

  describe 'the session and the buckets' do
    let!(:budget) { start(ada, [ben], title: 'Budget-Giraffe') }

    before do
      sign_in ben
      get list_path
      expect(response).to have_http_status(:ok)
    end

    # The page asks, not the person: colleagues who write every twenty minutes
    # would otherwise keep an abandoned list signed in for good.
    it 'moves neither the session clock nor the presence, while the page itself moves both' do
      before_refetch = expires_at
      seen = ben.reload.last_seen_at

      travel 20.minutes
      refetch
      expect_list_alone(budget.id)

      expect(expires_at).to eq(before_refetch)
      expect(ben.reload.last_seen_at).to eq(seen)

      # The same address without live=1 is the person's own request.
      get list_path
      expect(response).to have_http_status(:ok)

      expect(Time.zone.parse(expires_at)).to be > Time.zone.parse(before_refetch)
      expect(ben.reload.last_seen_at).to be > seen
    end

    # The address of the refetch keeps the page size of the page that asks. Sent
    # by the page, it draws that size and stores nothing: a tab left open with
    # another size would otherwise put back a setting the person changed since.
    it 'draws the page size of its address and leaves the stored one alone, while the page itself stores it' do
      start(ada, [ben], title: 'Zweite Sache')
      get list_path(items: 50)
      expect(ben.reload.items_per_page_preference).to eq(50)

      refetch(items: 1)

      expect(response).to have_http_status(:ok)
      expect(row_ids(markup).size).to eq(1)
      expect(ben.reload.items_per_page_preference).to eq(50)

      # The same address without live=1 is the person's own choice.
      get list_path(items: 1)
      expect(ben.reload.items_per_page_preference).to eq(1)
    end

    it 'lets the session end when it would have ended without the open list' do
      travel 20.minutes
      refetch
      expect_list_alone(budget.id)

      travel ben.timeout_in - 20.minutes + 1.second
      refetch

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).not_to include('Budget-Giraffe')
    end

    it 'counts in the bucket of the person and never in the bucket of the address' do
      get list_path
      by_address = counted.fetch('requests/ip').fetch(:count)

      3.times do |index|
        refetch
        expect_list_alone(budget.id)
        expect(counted.fetch('conversation_live/user')).to include(discriminator: ben.id, count: index + 1)
        expect(counted).not_to have_key('requests/ip')
      end

      # The address has counted the page, and none of the three refetches.
      get list_path
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1', count: by_address + 1)
      expect(counted).not_to have_key('conversation_live/user')
    end

    it 'gives two people behind one address a budget each' do
      2.times { refetch }
      expect(counted.fetch('conversation_live/user')).to include(discriminator: ben.id, count: 2)

      sign_out ben
      sign_in ada
      refetch

      expect_list_alone(budget.id)
      expect(counted.fetch('conversation_live/user')).to include(discriminator: ada.id, count: 1)
      expect(counted).not_to have_key('requests/ip')
    end

    it 'shares the one bucket of what a page sends by itself with the live load of a conversation' do
      refetch
      get timeline_organisation_conversation_path(organisation, budget, after: 1, live: 1),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html', 'X-Requested-With' => 'XMLHttpRequest' }

      expect(response).to have_http_status(:ok)
      expect(counted.fetch('conversation_live/user')).to include(discriminator: ben.id, count: 2)
    end
  end

  describe 'a page that may no longer ask' do
    let!(:budget) { start(ada, [ben], title: 'Budget-Giraffe') }

    # A session that ended is told so, with nothing to follow: the script asks
    # with redirect: "manual" and takes a 401 for "no answer".
    it 'answers 401 without a session, and after a sign-out elsewhere, with no way to follow' do
      refetch
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers['Location']).to be_nil
      expect(response.body).not_to include('Budget-Giraffe')

      sign_in ben
      refetch
      expect_list_alone(budget.id)

      ben.increment!(:session_version)
      refetch

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers['Location']).to be_nil
      expect(response.body).not_to include('Budget-Giraffe')
      # A request without a session counts by address.
      expect(counted.fetch('requests/ip')).to include(discriminator: '127.0.0.1')
      expect(counted).not_to have_key('conversation_live/user')
    end

    it 'answers 404 once conversations are switched off' do
      sign_in ben
      refetch
      expect_list_alone(budget.id)

      switch_conversations(on: false)
      refetch

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include('Budget-Giraffe')
    end

    # In front of every controller of an organisation: the way to the picker.
    # The script does not follow it; the page leaves, as a visit would.
    it 'sends a member who was deactivated to the organisation picker' do
      sign_in ben
      refetch
      expect_list_alone(budget.id)

      in_org { Membership.where(user_id: ben.id, organisation_id: organisation.id).update_all(active: false) }
      refetch

      expect(response).to redirect_to(select_organisation_path)
      expect(response.body).not_to include('Budget-Giraffe')
    end
  end

  # The one answer to "did the page send this by itself", on requests built
  # like the browser's: path and query as the server hands them over.
  describe 'the predicate' do
    let(:person) { instance_double(User, id: 'user-1') }
    let(:list) { '/org/nord/conversations' }

    def request_to(address, method: 'GET', signed_in: true)
      path_info, query = address.split('?', 2)
      env = Rack::MockRequest.env_for('/', method: method, 'REMOTE_ADDR' => '192.168.0.1')
      env.merge!('PATH_INFO' => path_info, 'QUERY_STRING' => query.to_s)
      env['warden'] = instance_double(Warden::Proxy, user: signed_in ? person : nil)
      Rack::Attack::Request.new(env)
    end

    def bucket(name, request) = Rack::Attack.throttles.fetch(name).block.call(request)

    it 'knows the refetch of the list, also with a page, as HEAD, with a format and with padded slashes' do
      aggregate_failures do
        ["#{list}?live=1", "#{list}?page=2&live=1", "#{list}?live=1&viewport=mobile", "#{list}.html?live=1",
         "/#{list}/?live=1"].each do |address|
          expect(Rack::Attack.conversation_list_live?(request_to(address))).to be(true), address
          expect(Rack::Attack.conversation_live_request?(request_to(address))).to be(true), address
        end
        head = request_to("#{list}?live=1", method: 'HEAD')
        expect(Rack::Attack.conversation_live_request?(head)).to be(true)
      end
    end

    # The list above the organisations (GET /conversations) asks the same way, for its
    # own address. Left out, its refetch kept a session alive and counted by address.
    it 'knows the refetch of the list above the organisations as well' do
      aggregate_failures do
        ['/conversations?live=1', '/conversations?org=2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10&page=2&live=1',
         '/conversations.html?live=1', '//conversations/?live=1'].each do |address|
          request = request_to(address)
          expect(Rack::Attack.conversation_list_live?(request)).to be(true), address
          expect(bucket('conversation_live/user', request)).to eq('user-1'), address
          expect(bucket('requests/ip', request)).to be_nil, address
        end
      end
    end

    it 'takes nothing else for it' do
      aggregate_failures do
        { 'the page itself' => request_to(list),
          'the page with a lane' => request_to("#{list}?conversation=2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10"),
          'another value of live' => request_to("#{list}?live=10"),
          'a longer name' => request_to("#{list}?alive=1"),
          'starting a conversation' => request_to("#{list}?live=1", method: 'POST'),
          'another method' => request_to("#{list}?live=1", method: 'PATCH'),
          'the form' => request_to("#{list}/new?live=1"),
          'the recipients of the form' => request_to("#{list}/recipients?live=1"),
          'one conversation' => request_to("#{list}/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10?live=1"),
          'another list' => request_to('/org/nord/inbox?live=1'),
          'the list above the organisations itself' => request_to('/conversations'),
          'that list with a lane' => request_to('/conversations?conversation=2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10'),
          'a write to that list' => request_to('/conversations?live=1', method: 'POST'),
          'something below that list' => request_to('/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10?live=1'),
          'another list above the organisations' => request_to('/inbox?live=1'),
          'a path that ends like it' => request_to('/org/nord/projects/conversations?live=1'),
          'a path that starts like it' => request_to('/conversations_archive?live=1') }.each do |what, request|
          expect(Rack::Attack.conversation_list_live?(request)).to be(false), what
          expect(Rack::Attack.conversation_live_request?(request)).to be(false), what
          expect(bucket('conversation_live/user', request)).to be_nil, what
          expect(bucket('requests/ip', request)).to eq('192.168.0.1'), what
        end
      end
    end

    it 'counts the refetch of a signed-in person in their bucket, and one without a session by address' do
      signed_in = request_to("#{list}?live=1")
      expect(bucket('conversation_live/user', signed_in)).to eq('user-1')
      expect(bucket('requests/ip', signed_in)).to be_nil

      signed_out = request_to("#{list}?live=1", signed_in: false)
      expect(bucket('conversation_live/user', signed_out)).to be_nil
      expect(bucket('requests/ip', signed_out)).to eq('192.168.0.1')
    end

    it 'reads a query Rack cannot decode as text, without raising' do
      request = request_to("#{list}?page=%&live=1")

      expect { bucket('conversation_live/user', request) }.not_to raise_error
      expect(bucket('conversation_live/user', request)).to eq('user-1')
      expect { bucket('requests/ip', request) }.not_to raise_error
    end

    # Every visitor of the public demo is the same person: a bucket per person
    # would be one bucket for all of them.
    it 'counts the refetch by address in the public demo, where every visitor is one person' do
      allow(Lalabase::Demo).to receive(:enabled?).and_return(true)
      request = request_to("#{list}?live=1")

      expect(bucket('conversation_live/user', request)).to be_nil
      expect(bucket('requests/ip', request)).to eq('192.168.0.1')
    end

    # Loading the user is the first thing that touches the session, and the
    # bucket does it before any controller.
    it 'marks the refetch as no activity of the person before it loads them, and not the page' do
      refetched = request_to("#{list}?live=1")
      opened = request_to(list)
      [refetched, opened].each { |request| bucket('conversation_live/user', request) }

      expect(refetched.env['devise.skip_trackable']).to be(true)
      expect(opened.env).not_to have_key('devise.skip_trackable')
    end
  end
end
