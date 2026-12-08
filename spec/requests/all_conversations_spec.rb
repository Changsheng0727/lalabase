# frozen_string_literal: true

require 'rails_helper'

# What: "Alle Nachrichten", the conversations of a person above the organisations
#       (GET /conversations, AllConversationsController): one list over every organisation
#       in which conversations are on, a conversation or the form that starts one in the
#       lane beside it, and the list alone for the page that asks for its rows again.
# Why:  the page has no organisation and shows correspondence of several. Pinned:
#       * whom the page exists for (two or more active organisations, conversations on in
#         one of them), and where everybody else is led;
#       * a row only for a conversation the person reads now, in an organisation that is
#         on, each naming its organisation, the newest post first;
#       * `org` narrows and names nothing else: every other value is one 404;
#       * the lane alone for the frame, found through the read rule in the organisation
#         of the conversation, and ONE body for every id that names nothing;
#       * the form writes through the chosen organisation's own route and comes back here;
#       * no request of this page moves the organisation the session works in.
# How:  requests of a signed-in person, each refusal beside the same request of somebody
#       who gets through.
RSpec.describe 'The conversations above the organisations', :ci_guard, type: :request do
  let(:user) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:colleague) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:north) { create(:organisation, :conversations_enabled, name: 'Nordwind GmbH') }
  let(:south) { create(:organisation, :conversations_enabled, name: 'Suedhang AG') }
  # A member here as well, but conversations are off.
  let(:quiet) { create(:organisation, name: 'Mittelweg KG') }

  let(:frame) { { 'Turbo-Frame' => 'ticket_pane' } }

  before do
    switch_conversations(on: false)
    [north, south, quiet].each do |organisation|
      member(user, organisation)
      member(colleague, organisation, admin: true)
    end
    Prosopite.pause # the layout's render path repeats reads that are not this page's
    sign_in user
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(organisation, &) = ActsAsTenant.with_tenant(organisation, &)

  def member(person, organisation, admin: false, active: true)
    in_org(organisation) do
      role = admin ? create(:admin_role, organisation: organisation) : create(:role, organisation: organisation)
      create(:membership, user: person, organisation: organisation, role: role, active: active)
    end
  end

  # A conversation the colleague started with the reader, as the writer of conversations
  # writes it: the reader has one unread message, and the newest post stands `ago` back.
  def conversation_in(organisation, title:, ago: 1.hour, body: 'Guten Morgen', recipients: [user], author: colleague)
    in_org(organisation) do
      result = Actors::StartConversation.call(organisation: organisation, current_user: author,
                                              params: { title: title, body: body, recipient_ids: recipients.map(&:id) })
      raise result.errors.to_s unless result.success?

      result.resource.tap { |conversation| conversation.update_columns(last_post_at: ago.ago) }
    end
  end

  def page = Nokogiri::HTML(response.body)
  def wrapper = page.at_css('.all-conversations-page')
  def rows = page.css('[data-conversation-row]')
  def row(conversation) = page.at_css("#conversation_row_#{conversation.id}")
  def row_titles = rows.map { |each_row| each_row.at_css('.people-row__name').text.strip }
  def lane = page.at_css('turbo-frame#ticket_pane')
  def classes(node) = node['class'].to_s.split

  # A 404 the application raises leaves before the session is written, and the sign-in
  # of the test with it: an example that asks again signs in again.
  def expect_not_found
    expect(response).to have_http_status(:not_found)
    sign_in user
  end

  # A statement that reads a conversation table as its own: the first table it names.
  # The sidebar counts unread notifications per organisation, and the inbox rule in that
  # count names the conversations inside a notification statement; that is no read of
  # this page.
  def reads_conversation_table?(sql)
    sql[/\bFROM "(\w+)"/, 1].to_s.match?(/\Aconversation(?:s|_posts|_participants)\z/)
  end

  # When the session of the person ends, as the page that watches it is told.
  def expires_at
    get session_touch_path(check: 1), headers: { 'Accept' => 'application/json' }
    response.parsed_body.fetch('expires_at')
  end

  # The session works in north, set the way a person sets it: by opening a page of north.
  def work_in(organisation)
    get organisation_conversations_path(organisation)
    expect(session[:current_organisation_id]).to eq(organisation.id)
  end

  describe 'whom the page exists for' do
    it 'shows the page to a person with several organisations, conversations on in one of them' do
      get all_conversations_path, params: { locale: 'de' }

      expect(response).to have_http_status(:ok)
      expect(wrapper).to be_present
      expect(page.at_css('h1').text).to include('Alle Nachrichten')
      expect(page.at_css('title').text).to include('Alle Nachrichten')

      get all_conversations_path, params: { locale: 'en' }
      expect(page.at_css('h1').text).to include('All messages')
    end

    it 'answers 404 while conversations are on in none of the person\'s organisations' do
      [north, south].each { |organisation| organisation.update!(conversations_enabled: false) }

      get all_conversations_path
      expect_not_found

      get all_conversations_path(conversation: SecureRandom.uuid), headers: frame
      expect_not_found

      # The switch of the instance opens it for everybody.
      switch_conversations(on: true)
      get all_conversations_path
      expect(response).to have_http_status(:ok)
    end

    it 'leads a person with one organisation to the list of that organisation, with what the address named' do
      [south, quiet].each { |organisation| Membership.find_by(user: user, organisation: organisation).update!(active: false) }
      id = SecureRandom.uuid

      get all_conversations_path
      expect(response).to redirect_to(organisation_conversations_path(north))

      get all_conversations_path(conversation: id, org: north.id, page: 3)
      expect(response).to redirect_to(organisation_conversations_path(north, conversation: id))

      get all_conversations_path(new: 'conversation', viewport: 'mobile')
      expect(response).to redirect_to(organisation_conversations_path(north, new: 'conversation', viewport: 'mobile'))

      # A lane that follows the answer of a form is led on too: the list there answers it.
      get all_conversations_path(conversation: id), headers: frame
      expect(response).to redirect_to(organisation_conversations_path(north, conversation: id))
    end

    it 'answers a person whose one organisation is off, and a person without any, 404' do
      [north, south].each { |organisation| Membership.find_by(user: user, organisation: organisation).update!(active: false) }
      get all_conversations_path
      expect_not_found

      Membership.find_by(user: user, organisation: quiet).update!(active: false)
      get all_conversations_path
      expect(response).to have_http_status(:not_found)
    end

    # The switch of the instance says conversations are on in every organisation. A person
    # without an active one has none to read or to write in: until 2026-12-05 the page
    # showed them an empty list and a "+" that led nowhere.
    it 'answers a person without an active organisation 404 while the switch of the instance is on as well' do
      [north, south, quiet].each { |organisation| Membership.find_by(user: user, organisation: organisation).update!(active: false) }
      switch_conversations(on: true)

      get all_conversations_path
      expect_not_found
      get all_conversations_path(new: 'conversation'), headers: frame
      expect_not_found
      get all_conversations_path(live: 1), headers: { 'X-Requested-With' => 'XMLHttpRequest', 'Accept' => 'text/html' }
      expect(response).to have_http_status(:not_found)
    end

    it 'leads nobody who is not signed in anywhere but to the sign-in' do
      sign_out user

      get all_conversations_path
      expect(response).to redirect_to(new_user_session_path)
    end
  end

  describe 'the list' do
    let!(:north_old) { conversation_in(north, title: 'Nord, alt', ago: 3.hours) }
    let!(:south_new) { conversation_in(south, title: 'Sued, neu', ago: 1.hour, body: 'Das Angebot steht.') }
    let!(:north_mid) { conversation_in(north, title: 'Nord, mittel', ago: 2.hours) }
    let!(:off) { conversation_in(quiet, title: 'Aus-Tapir') }
    let!(:foreign) { conversation_in(north, title: 'Fremd-Okapi', recipients: [create(:user).tap { |other| member(other, north) }]) }

    it 'lists the conversations of every organisation that is on, the newest post first, each naming its organisation' do
      get all_conversations_path

      expect(response).to have_http_status(:ok)
      expect(row_titles).to eq(['Sued, neu', 'Nord, mittel', 'Nord, alt'])
      expect(rows.map { |each_row| each_row.at_css('[data-conversation-organisation]').text.strip })
        .to eq(['Suedhang AG', 'Nordwind GmbH', 'Nordwind GmbH'])
      expect(response.body).not_to include('Aus-Tapir')
      expect(response.body).not_to include('Fremd-Okapi')
      expect(response.body).not_to include(off.id)
      expect(response.body).not_to include(foreign.id)
    end

    it 'draws the row of the list of one organisation: the dot, the count, the last message and the time' do
      get all_conversations_path, params: { locale: 'de' }

      newest = row(south_new)
      expect(newest['data-unread']).not_to be_nil
      expect(newest.at_css('[data-conversation-dot]')).to be_present
      expect(newest.at_css('[data-conversation-unread]').text.strip).to eq('1 neu')
      expect(newest.at_css('[data-conversation-last]').text.strip).to eq('Ada Autorin: Das Angebot steht.')
      expect(newest.at_css('time')['datetime']).to be_present
    end

    # Two conversations with one title in two organisations were one name to a screen
    # reader until 2026-12-05: the name of a row's link says its organisation as well.
    it 'names the organisation in the name of the link of a row' do
      twin_north = conversation_in(north, title: 'Jahresplanung', ago: 10.minutes)
      twin_south = conversation_in(south, title: 'Jahresplanung', ago: 5.minutes)

      get all_conversations_path, params: { locale: 'de' }

      opens = I18n.t('views.organisations.conversations.index.open', name: 'Jahresplanung', locale: :de, raise: true)
      unread = I18n.t('views.organisations.conversations.index.unread_label', count: 1, locale: :de, raise: true)
      expect(row(twin_south).at_css('a')['aria-label']).to eq("#{opens}, Suedhang AG, #{unread}")
      expect(row(twin_north).at_css('a')['aria-label']).to eq("#{opens}, Nordwind GmbH, #{unread}")
    end

    it 'opens a row in the lane of this page, never in a list of an organisation' do
      get all_conversations_path

      link = row(south_new).at_css('a')
      expect(link['href']).to eq(all_conversations_path(conversation: south_new.id))
      expect(link['data-list-row-url-value']).to eq(all_conversations_path(conversation: south_new.id))
      expect(link['data-turbo-frame']).to eq('ticket_pane')
      expect(wrapper['data-index-url']).to eq(all_conversations_path)
      expect(wrapper['data-controller'].split).to include('layout-toggle', 'index-page', 'lane-draft-guard')
      expect(rows.map { |each_row| each_row.at_css('a')['href'] }).to all(start_with('/conversations?'))
    end

    it 'has no row for a conversation the person no longer reads' do
      get all_conversations_path
      expect(row_titles).to include('Sued, neu', 'Nord, alt')

      in_org(south) { ConversationParticipant.where(conversation_id: south_new.id, user_id: user.id).delete_all }
      Membership.find_by(user: user, organisation: north).update!(active: false)
      # Still two active organisations (south and the quiet one), one of them on.
      get all_conversations_path

      expect(response).to have_http_status(:ok)
      expect(rows).to be_empty
      expect(page.at_css('[data-conversation-empty]')).to be_present
      expect(response.body).not_to include('Sued, neu')
      expect(response.body).not_to include('Nord, alt')
    end

    it 'lists an organisation once conversations are switched on in it' do
      get all_conversations_path
      expect(response.body).not_to include('Aus-Tapir')

      quiet.update!(conversations_enabled: true)
      get all_conversations_path

      expect(row_titles).to include('Aus-Tapir')
    end

    describe 'narrowed to one organisation' do
      def select = page.at_css('select#all-conversations-organisation')

      it 'offers the organisations that are on, and none that is off' do
        get all_conversations_path, params: { locale: 'de' }

        expect(select['name']).to eq('org')
        expect(select.css('option').map { |option| [option.text, option['value']] })
          .to eq([['Alle Organisationen', ''], ['Nordwind GmbH', north.id], ['Suedhang AG', south.id]])
        expect(select.at_css('option[selected]')).to be_nil
        form = select.ancestors('form').first
        expect(form['action']).to eq(all_conversations_path)
        expect(form['method']).to eq('get')
        expect(form['data-turbo-frame']).to eq('_top')
      end

      it 'shows the conversations of the organisation `org` names, and says which' do
        get all_conversations_path(org: south.id)

        expect(response).to have_http_status(:ok)
        expect(row_titles).to eq(['Sued, neu'])
        expect(select.at_css('option[selected]')['value']).to eq(south.id)
      end

      it 'answers 404 for everything that names no organisation of the list' do
        left = create(:organisation, :conversations_enabled, name: 'Ehemals GmbH')
        member(user, left, active: false)
        stranger = create(:organisation, :conversations_enabled, name: 'Fremd AG')
        get all_conversations_path(org: north.id)
        expect(response).to have_http_status(:ok)

        [quiet.id, left.id, stranger.id, SecureRandom.uuid, 'not-an-id'].each do |org|
          get all_conversations_path(org: org)
          expect(response).to have_http_status(:not_found), org
          expect(response.body).not_to include('Nord, alt')
          sign_in user
        end
        get all_conversations_path, params: { org: [north.id] }
        expect(response).to have_http_status(:not_found)
      end

      # The open list asks for its rows by itself, is answered 404 once its organisation
      # is gone, and visits the address (conversation-list-live). That visit is a page:
      # until 2026-12-05 the answer was a bare status, and the visit drew an empty page.
      # (The body here is the page the test environment draws for a raised 404; in
      # production it is public/404.html.)
      it 'answers a narrowing that names nothing as an address that does not exist, with a page' do
        Membership.find_by!(user: user, organisation: south).update!(active: false)

        get all_conversations_path(org: south.id, live: 1), headers: { 'X-Requested-With' => 'XMLHttpRequest' }
        expect_not_found
        expect(response.body).not_to include('Sued, neu')

        get all_conversations_path(org: south.id)
        expect(response).to have_http_status(:not_found)
        expect(response.body).to be_present
        expect(response.body).not_to include('Sued, neu')
      end

      it 'offers no choice while one organisation contributes' do
        south.update!(conversations_enabled: false)

        get all_conversations_path

        expect(response).to have_http_status(:ok)
        expect(select).to be_nil
        expect(row_titles).to eq(['Nord, mittel', 'Nord, alt'])
      end
    end

    describe 'in pages' do
      it 'cuts the page after the merge and links to the next one with the list state' do
        get all_conversations_path(items: 2, org: '')
        expect(row_titles).to eq(['Sued, neu', 'Nord, mittel'])

        get all_conversations_path(items: 2, page: 2)
        expect(row_titles).to eq(['Nord, alt'])

        get all_conversations_path(items: 1, org: north.id)
        expect(row_titles).to eq(['Nord, mittel'])
        following = page.at_css('.pagination-container-compact a[href*="page=2"]')
        expect(Rack::Utils.parse_nested_query(URI(following['href']).query)).to include('org' => north.id, 'page' => '2')
        expect(URI(following['href']).path).to eq(all_conversations_path)
      end

      it 'answers a page behind the end with the last page' do
        get all_conversations_path(items: 2, page: 99)

        expect(response).to have_http_status(:ok)
        expect(row_titles).to eq(['Nord, alt'])
      end
    end

    describe 'what it reads' do
      # Every statement the page sends, the ones the query cache answers included: whether a
      # preload finds its twin in the cache depends on the order of the ids it names, which
      # the random ids of the rows decide. Counted without them, the same page differed by
      # one statement from run to run.
      def statements
        count = 0
        sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
          count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION])
        end
        yield
        count
      ensure
        ActiveSupport::Notifications.unsubscribe(sub)
      end

      it 'reads the page with the same number of statements for three rows and for ten' do
        get all_conversations_path # what the first page of a process loads once
        few = statements { get all_conversations_path }
        expect(rows.size).to eq(3)

        7.times { |index| conversation_in(index.even? ? north : south, title: "Mehr #{index}") }

        many = statements { get all_conversations_path }
        expect(rows.size).to eq(10)
        expect(many).to eq(few)
      end

      it 'reads every conversation table under the tenant of its organisation, and leaves none set' do
        tenants = []
        sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
          tenants << ActsAsTenant.current_tenant if reads_conversation_table?(payload[:sql])
        end

        get all_conversations_path

        expect(row_titles.size).to eq(3)
        expect(tenants).not_to be_empty
        expect(tenants.uniq).to contain_exactly(north, south)
        expect(ActsAsTenant.current_tenant).to be_nil
      ensure
        ActiveSupport::Notifications.unsubscribe(sub)
      end
    end

    it 'leaves the organisation the session works in where it is' do
      work_in(north)

      get all_conversations_path(org: south.id)
      expect(response).to have_http_status(:ok)
      get all_conversations_path(conversation: south_new.id), headers: frame
      expect(response).to have_http_status(:ok)

      expect(session[:current_organisation_id]).to eq(north.id)
    end

    # What the lane sends goes to the routes of the conversation's organisation, as a
    # script of this page: a reply and the read of what the page showed.
    it 'leaves it there after a reply and a read sent from the lane of this page as well' do
      work_in(north)
      from_this_page = { 'Accept' => 'text/vnd.turbo-stream.html',
                         'Referer' => "http://www.example.com#{all_conversations_path(conversation: south_new.id)}" }
      first = in_org(south) { ConversationPost.where(conversation_id: south_new.id).in_order.last }

      post organisation_conversation_posts_path(south, south_new),
           params: { post: { body: 'Antwort von oben' }, seen_up_to: first.id, after: first.position }, headers: from_this_page
      expect(response).to have_http_status(:ok)
      expect(in_org(south) { ConversationPost.where(conversation_id: south_new.id).count }).to eq(2)
      patch read_organisation_conversation_path(south, south_new), params: { up_to: first.id }, headers: from_this_page
      expect(response).to have_http_status(:ok)

      expect(session[:current_organisation_id]).to eq(north.id)
      # The reply leads the list above, with the reader's own words as its last line.
      get all_conversations_path
      expect(row_titles.first).to eq('Sued, neu')
      expect(row(south_new).at_css('[data-conversation-last]').text).to include('Antwort von oben')
    end
  end

  describe 'the main action' do
    def plus = page.css('.all-conversations-page .people-head a[data-conversation-new]')

    it 'is one square "+" in the head that opens the form in the lane of this page' do
      get all_conversations_path, params: { locale: 'de' }

      expect(plus.size).to eq(1)
      expect(plus.first['title']).to eq('Neue Nachricht')
      expect(plus.first['aria-label']).to eq('Neue Nachricht')
      expect(plus.first['href']).to eq(all_conversations_path(new: 'conversation'))
      expect(plus.first['data-turbo-frame']).to eq('ticket_pane')
      expect(plus.first['data-lane-link-url-value']).to eq(all_conversations_path)
      expect(page.css('.all-conversations-page .people-head a, .all-conversations-page .people-head button').size).to eq(1)
    end

    it 'leads from the empty list to the form in the lane' do
      get all_conversations_path

      expect(page.at_css('[data-conversation-empty] a')['href']).to eq(all_conversations_path(new: 'conversation'))
    end

    # The form opened from a narrowed list knows where to write: "In" stands on that
    # organisation. The link of the empty list (and the address the "+" names) dropped the
    # narrowing until 2026-12-05, and the writer chose the organisation a second time.
    it 'keeps the narrowing of the list in the way to the form, also in the list the page asked for again' do
      to_form = all_conversations_path(org: south.id, new: 'conversation')

      get all_conversations_path(org: south.id)
      expect(page.at_css('[data-conversation-empty] a')['href']).to eq(to_form)
      expect(plus.first['href']).to eq(to_form)

      get all_conversations_path(org: south.id, live: 1), headers: { 'X-Requested-With' => 'XMLHttpRequest', 'Accept' => 'text/html' }
      expect(page.at_css('[data-conversation-empty] a')['href']).to eq(to_form)
    end
  end

  describe 'the lane' do
    let!(:north_one) { conversation_in(north, title: 'Nord-Giraffe', ago: 2.hours) }
    let!(:south_one) { conversation_in(south, title: 'Sued-Zebra', ago: 1.hour) }

    def lane_alone(**query) = get(all_conversations_path(**query), headers: frame)

    it 'draws the page with the lane shut while the address names none' do
      get all_conversations_path

      expect(classes(wrapper)).not_to include('show-content')
      expect(classes(wrapper.at_css('.layout'))).to include('layout--lane', 'hide-content')
      expect(lane['src']).to be_nil
      expect(lane.at_css('.inbox-lane-content')).to be_nil
      expect(page.css('.selected-row')).to be_empty
    end

    it 'draws the page with the lane open and lets its frame ask this address for the conversation' do
      get all_conversations_path(conversation: south_one.id, org: south.id)

      expect(response).to have_http_status(:ok)
      expect(classes(wrapper)).to include('show-content')
      expect(classes(wrapper.at_css('.layout'))).to include('show-content')
      expect(lane['src']).to eq(all_conversations_path(conversation: south_one.id, org: south.id))
      expect(classes(row(south_one).at_css('a'))).to include('selected-row')
      # The page itself reads no conversation for the lane: nothing of it stands in the frame yet.
      expect(lane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end

    it 'answers the frame with the lane alone, in the organisation of the conversation' do
      work_in(north)

      lane_alone(conversation: south_one.id)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('<html')
      expect(lane.at_css('.inbox-lane-head__project').text.strip).to eq('Suedhang AG')
      expect(lane.at_css('a.inbox-lane-actions__open')['href']).to eq(organisation_conversation_path(south, south_one))
      expect(lane.at_css('a.inbox-lane-actions__open')['target']).to eq('_top')
      expect(lane.at_css('turbo-frame#ticket_display_frame')['src'])
        .to eq(organisation_conversation_path(south, south_one, frame: 'content', frame_id: 'ticket_display_frame'))
      expect(lane.at_css('[data-lane-close]')).to be_present
      expect(page.at_css('[data-conversation-list]')).to be_nil
      expect(session[:current_organisation_id]).to eq(north.id)
      expect(ActsAsTenant.current_tenant).to be_nil
    end

    it 'reads nothing by opening the lane' do
      lane_alone(conversation: south_one.id)

      unread = in_org(south) { Notification.inbox_unread(user, south).where(notifiable_id: south_one.id).count }
      expect(unread).to eq(1)
    end

    # ONE answer for an id that names nothing the reader reads in an organisation that is
    # on: never a 403, never a title, never the name of an organisation.
    it 'answers every id that names nothing with one body' do
      off = conversation_in(quiet, title: 'Aus-Tapir')
      stranger = create(:user).tap { |other| member(other, north) }
      foreign = conversation_in(north, title: 'Fremd-Okapi', recipients: [stranger])
      ended = conversation_in(south, title: 'Vorbei-Lama')
      in_org(south) { ConversationParticipant.where(conversation_id: ended.id, user_id: user.id).delete_all }

      lane_alone(conversation: south_one.id)
      shown = response.body
      expect(shown).to include('ticket_display_frame')

      lane_alone(conversation: SecureRandom.uuid)
      expect(response).to have_http_status(:ok)
      missing = response.body
      expect(missing).to include(I18n.t('views.organisations.conversations.lane.missing_title'))
      expect(missing).not_to include('ticket_display_frame')

      [off.id, foreign.id, ended.id, 'not-an-id', "#{south_one.id}x"].each do |id|
        lane_alone(conversation: id)
        expect(response).to have_http_status(:ok), id
        expect(response.body).to eq(missing), id
      end
      expect(missing).not_to include('Suedhang', 'Nordwind', 'Mittelweg')
    end

    it 'answers the same body once the membership in the organisation of the conversation was deactivated' do
      lane_alone(conversation: SecureRandom.uuid)
      missing = response.body
      lane_alone(conversation: north_one.id)
      expect(response.body).not_to eq(missing)

      Membership.find_by(user: user, organisation: north).update!(active: false)
      lane_alone(conversation: north_one.id)

      expect(response.body).to eq(missing)
    end

    describe 'with the form' do
      def form = lane.at_css('#new_conversation_form')
      def organisations_offered = form.css('select#conversation_in option').map { |option| [option.text, option['value']] }

      it 'offers the organisations that are on in "In", chooses none, and waits with "Senden"' do
        lane_alone(new: 'conversation', locale: 'de')

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include('<html')
        expect(organisations_offered.reject { |_text, value| value.blank? })
          .to eq([['Nordwind GmbH', north.id], ['Suedhang AG', south.id]])
        expect(form.at_css('select#conversation_in option[selected]')).to be_nil
        expect(form['action']).to eq('')
        expect(form.at_css('input[name="lane"]')['value']).to eq('above')
        expect(form.at_css('button[type="submit"]')['disabled']).not_to be_nil
        expect(form.at_css("select#conversation_in option[value=\"#{south.id}\"]")['data-create-url'])
          .to eq(organisation_conversations_path(south))
        # Sent to the whole page, as the form of the list of one organisation is: its
        # answer is this page again, with the new conversation as a row and open in the lane.
        expect(form['data-turbo-frame']).to eq('_top')
        expect(form['data-turbo-action']).to eq('advance')
      end

      # A tab narrowed to one organisation stays open while conversations are switched off
      # there. Until 2026-12-05 its "+" opened the form in the one organisation that was
      # left, without a word: only the list looked at the narrowing.
      it 'draws no form and no conversation for a narrowing that names no organisation of the list, and leads a phone nowhere' do
        south.update!(conversations_enabled: false)
        lane_alone(conversation: SecureRandom.uuid)
        missing = response.body

        lane_alone(new: 'conversation', org: south.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to eq(missing)
        expect(response.body).not_to include('Nordwind GmbH')

        lane_alone(conversation: north_one.id, org: south.id)
        expect(response.body).to eq(missing)

        get all_conversations_path(new: 'conversation', org: south.id, viewport: 'mobile')
        expect_not_found
        get all_conversations_path(conversation: north_one.id, org: south.id, viewport: 'mobile')
        expect_not_found

        # The same addresses without the narrowing lead where they led.
        lane_alone(new: 'conversation')
        expect(form['action']).to eq(organisation_conversations_path(north))
        get all_conversations_path(new: 'conversation', viewport: 'mobile')
        expect(response).to redirect_to(new_organisation_conversation_path(north))
      end

      it 'writes "In" where the list is narrowed to one organisation, and carries that list state' do
        lane_alone(new: 'conversation', org: south.id)

        expect(form.at_css('select#conversation_in option[selected]')['value']).to eq(south.id)
        expect(form['action']).to eq(organisation_conversations_path(south))
        expect(form.at_css('button[type="submit"]')['disabled']).to be_nil
        expect(form.at_css('input[name="list[org]"]')['value']).to eq(south.id)
        expect(lane.at_css('turbo-frame#conversation_recipients')['src'])
          .to eq(recipients_organisation_conversations_path(south))
      end

      it 'names the one organisation that is on as plain text' do
        south.update!(conversations_enabled: false)

        lane_alone(new: 'conversation')

        expect(form.at_css('select#conversation_in')).to be_nil
        expect(form.at_css('[data-conversation-in]').text).to eq('Nordwind GmbH')
        expect(form['action']).to eq(organisation_conversations_path(north))
      end

      it 'draws the page with the lane open and lets its frame ask for the form' do
        get all_conversations_path(new: 'conversation')

        expect(classes(wrapper)).to include('show-content')
        expect(lane['src']).to eq(all_conversations_path(new: 'conversation'))
      end

      it 'starts a conversation in the second organisation, comes back to this page with it open, and the session stays in the first' do
        work_in(north)

        post organisation_conversations_path(south),
             params: { lane: 'above', conversation: { body: 'Von oben', recipient_ids: [colleague.id] } }

        started = in_org(south) { Conversation.where(creator_id: user.id).sole }
        expect(response).to have_http_status(:see_other)
        expect(URI(response.location).path).to eq(all_conversations_path)
        expect(Rack::Utils.parse_nested_query(URI(response.location).query)).to eq('conversation' => started.id)
        expect(session[:current_organisation_id]).to eq(north.id)

        # The form left the frame: the answer is the page, the new conversation is the
        # first row of its list, and the lane asks for it.
        get response.location
        expect(response).to have_http_status(:ok)
        expect(rows.first['data-conversation-row']).to eq(started.id)
        expect(row(started).at_css('a.selected-row')).to be_present
        expect(lane['src']).to eq(all_conversations_path(conversation: started.id))
        expect(session[:current_organisation_id]).to eq(north.id)

        get lane['src'], headers: frame
        expect(lane.at_css('turbo-frame#ticket_display_frame')['src'])
          .to eq(organisation_conversation_path(south, started, frame: 'content', frame_id: 'ticket_display_frame'))
        expect(lane.at_css('.inbox-lane-head__project').text.strip).to eq('Suedhang AG')
      end

      # The form is sent to the whole page, and a controller of an organisation cannot
      # draw the page above them: a refusal comes as a stream that puts the form back
      # into the frame of the lane, with its text and why.
      it 'draws a refused form again in the lane of this page, by a stream that names the frame of the lane' do
        post organisation_conversations_path(south),
             params: { lane: 'above', list: { org: south.id }, conversation: { body: 'Ohne Empfaenger', recipient_ids: [] } },
             headers: { 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml',
                        'Referer' => "http://www.example.com#{all_conversations_path(new: 'conversation', org: south.id)}" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.media_type).to eq('text/vnd.turbo-stream.html')
        streams = Nokogiri::HTML5.fragment(response.body).css('turbo-stream')
        expect(streams.map { |stream| [stream['action'], stream['target']] }).to eq([%w[replace ticket_pane]])
        redrawn = Nokogiri::HTML5.fragment(streams.first.at_css('template').inner_html)
        form = redrawn.at_css('turbo-frame#ticket_pane #new_conversation_form')
        expect(form.at_css('textarea#conversation_body').text).to include('Ohne Empfaenger')
        expect(redrawn.at_css('#conversation-form-error')).to be_present
        expect(form['data-turbo-frame']).to eq('_top')
        expect(form['action']).to eq(organisation_conversations_path(south))
        expect(form.at_css('select#conversation_in option[selected]')['value']).to eq(south.id)
        expect(form.at_css('input[name="list[org]"]')['value']).to eq(south.id)
        expect(in_org(south) { Conversation.where(creator_id: user.id).count }).to eq(0)
      end

      it 'comes back to the list as it was narrowed, and takes nothing else of the form for a list state' do
        post organisation_conversations_path(south),
             params: { lane: 'above', list: { org: south.id, search: 'x', evil: 'y' },
                       conversation: { body: 'Eingeengt', recipient_ids: [colleague.id] } }, headers: frame
        started = in_org(south) { Conversation.where(creator_id: user.id).sole }
        expect(Rack::Utils.parse_nested_query(URI(response.location).query))
          .to eq('conversation' => started.id, 'org' => south.id)

        post organisation_conversations_path(south),
             params: { lane: 'above', list: { org: 'not-an-id' },
                       conversation: { body: 'Unsinn', recipient_ids: [colleague.id] } }, headers: frame
        expect(Rack::Utils.parse_nested_query(URI(response.location).query).keys).to eq(['conversation'])
      end
    end
  end

  describe 'the list alone, for the page that asks for its rows again' do
    include ActiveSupport::Testing::TimeHelpers

    let!(:north_one) { conversation_in(north, title: 'Nord-Giraffe', ago: 2.hours) }
    let!(:south_one) { conversation_in(south, title: 'Sued-Zebra', ago: 1.hour) }

    let(:by_the_page) { { 'X-Requested-With' => 'XMLHttpRequest', 'Accept' => 'text/html' } }

    it 'names the address the page asks in its markup: its own, as it was asked, with live=1' do
      get all_conversations_path(org: south.id, items: 10)

      mount = page.at_css('[data-controller~="conversation-list-live"]')
      asked = URI(mount['data-conversation-list-live-url-value'])
      expect(asked.path).to eq(all_conversations_path)
      expect(Rack::Utils.parse_nested_query(asked.query)).to eq('org' => south.id, 'items' => '10', 'live' => '1')
      # No count is heard above the organisations: the list asks when it is looked at
      # again and after the reader's own reply.
      expect(mount['data-conversation-list-live-messages-value']).to be_nil
      expect(mount.at_css('#conversation_list[data-conversation-list-live-target="list"]')).to be_present
    end

    it 'answers the list alone, through the same read' do
      get all_conversations_path(live: 1), headers: by_the_page

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('<html')
      expect(response.media_type).to eq('text/html')
      expect(page.at_css('#conversation_list[data-conversation-list-live-target="list"]')).to be_present
      expect(row_titles).to eq(%w[Sued-Zebra Nord-Giraffe])
      expect(rows.map { |each_row| each_row.at_css('a')['href'] })
        .to eq([all_conversations_path(conversation: south_one.id), all_conversations_path(conversation: north_one.id)])
      expect(page.at_css('turbo-frame#ticket_pane')).to be_nil
    end

    it 'keeps the narrowing and looks no lane up' do
      get all_conversations_path(live: 1, org: north.id, conversation: 'not-an-id'), headers: by_the_page

      expect(response).to have_http_status(:ok)
      expect(row_titles).to eq(%w[Nord-Giraffe])
      expect(page.css('.selected-row')).to be_empty
    end

    it 'names no page of the list alone in a link of its pagination' do
      get all_conversations_path(live: 1, items: 1), headers: by_the_page

      following = page.at_css('.pagination-container-compact a[href*="page=2"]')
      expect(Rack::Utils.parse_nested_query(URI(following['href']).query).keys).not_to include('live')
    end

    # The page asks, not the person: an abandoned list must not stay signed in for as
    # long as others write.
    it 'moves neither the session clock nor the presence, while the page itself moves both' do
      get all_conversations_path
      before_refetch = expires_at
      seen = user.reload.last_seen_at

      travel 20.minutes
      get all_conversations_path(live: 1), headers: by_the_page
      expect(response).to have_http_status(:ok)
      expect(row_titles).to eq(%w[Sued-Zebra Nord-Giraffe])

      expect(expires_at).to eq(before_refetch)
      expect(user.reload.last_seen_at).to eq(seen)

      # The same address without live=1 is the person's own request.
      get all_conversations_path
      expect(response).to have_http_status(:ok)

      expect(Time.zone.parse(expires_at)).to be > Time.zone.parse(before_refetch)
      expect(user.reload.last_seen_at).to be > seen
    end

    # With the throttle in front, its bucket says "the page asks" before any controller
    # loads the person. The controller says the same by itself, for a request that
    # reaches it without that (the middleware switched off, the public demo).
    it 'leaves the session clock alone without the throttle in front as well' do
      enabled_was = Rack::Attack.enabled
      Rack::Attack.enabled = false
      get all_conversations_path
      before_refetch = expires_at

      travel 20.minutes
      get all_conversations_path(live: 1), headers: by_the_page
      expect(response).to have_http_status(:ok)

      expect(expires_at).to eq(before_refetch)
    ensure
      Rack::Attack.enabled = enabled_was
    end

    it 'stores no page size the address of the refetch names' do
      get all_conversations_path(items: 10)
      expect(user.reload.items_per_page_preference).to eq(10)

      get all_conversations_path(live: 1, items: 50), headers: by_the_page

      expect(user.reload.items_per_page_preference).to eq(10)
    end

    it 'answers 404 once conversations are off everywhere, so the page stops asking' do
      [north, south].each { |organisation| organisation.update!(conversations_enabled: false) }

      get all_conversations_path(live: 1), headers: by_the_page

      expect(response).to have_http_status(:not_found)
    end
  end

  # The answer of a read draws the row of its conversation again. Both lists draw a row
  # with one id, and the answer arrives when it arrives: until 2026-12-05 one that came
  # after the reader had gone on to the other list drew its row there, with the link and
  # without the organisation of the list it was asked from. The page names the list it
  # draws by a token of its own, the read says that token, and the answer draws into
  # that list and no other.
  describe 'the answer of a read, drawn into this page' do
    let!(:south_one) { conversation_in(south, title: 'Sued-Zebra') }
    let(:above) { "http://www.example.com#{all_conversations_path(conversation: south_one.id)}" }

    def list_scope = page.at_css('[data-controller~="conversation-list-live"]')['data-conversation-list-scope']

    def book_read(referer:, list_scope:)
      newest = in_org(south) { ConversationPost.where(conversation_id: south_one.id).in_order.last }
      patch read_organisation_conversation_path(south, south_one), params: { up_to: newest.id, list_scope: list_scope }.compact,
                                                                   headers: { 'Accept' => 'text/vnd.turbo-stream.html',
                                                                              'Referer' => referer }
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML5.fragment(response.body).css('turbo-stream')
    end

    def row_stream(streams) = streams.select { |stream| "#{stream['target']}#{stream['targets']}".include?('conversation_row_') }

    it 'names its list by a token of its own, another one for every page, and none in the list it asks for again' do
      get all_conversations_path
      first = list_scope
      get all_conversations_path
      second = list_scope

      expect(first).to match(/\A[0-9a-f]{32}\z/)
      expect(second).to match(/\A[0-9a-f]{32}\z/)
      expect(second).not_to eq(first)

      get all_conversations_path(live: 1), headers: { 'X-Requested-With' => 'XMLHttpRequest', 'Accept' => 'text/html' }
      expect(response.body).not_to include('data-conversation-list-scope')
    end

    it 'draws the row into the list that asked, with this page\'s address and its organisation, read' do
      get all_conversations_path
      scope = list_scope

      stream = row_stream(book_read(referer: above, list_scope: scope)).sole

      expect(stream['action']).to eq('replace')
      expect(stream['target']).to be_nil
      expect(stream['targets']).to eq("[data-conversation-list-scope='#{scope}'] #conversation_row_#{south_one.id}")
      redrawn = Nokogiri::HTML5.fragment(stream.at_css('template').inner_html)
      link = redrawn.at_css('a')
      expect(link['href']).to eq(all_conversations_path(conversation: south_one.id))
      expect(link['data-list-row-url-value']).to eq(all_conversations_path(conversation: south_one.id))
      expect(redrawn.at_css('[data-conversation-organisation]').text.strip).to eq('Suedhang AG')
      expect(redrawn.at_css('[data-conversation-dot]')).to be_nil
    end

    it 'draws the row of the organisation\'s own list for a page of that organisation' do
      stream = row_stream(book_read(referer: "http://www.example.com#{organisation_conversations_path(south, conversation: south_one.id)}",
                                    list_scope: 'ab' * 16)).sole

      redrawn = Nokogiri::HTML5.fragment(stream.at_css('template').inner_html)
      expect(stream['targets']).to eq("[data-conversation-list-scope='#{'ab' * 16}'] #conversation_row_#{south_one.id}")
      expect(redrawn.at_css('a')['href']).to eq(organisation_conversations_path(south, conversation: south_one.id))
      expect(redrawn.at_css('[data-conversation-organisation]')).to be_nil
    end

    it 'draws no row for a read that names no list, or names one in words no page writes' do
      [nil, '', 'ab' * 15, 'AB' * 16, "#{'ab' * 16}'] *, [x='", 'zz' * 16].each do |named|
        streams = book_read(referer: above, list_scope: named)

        expect(row_stream(streams)).to be_empty, named.inspect
        expect(streams.pluck('target')).to include('nav_notifications_count'), named.inspect
        expect(response.body).not_to include('Sued-Zebra'), named.inspect
      end
    end
  end

  describe 'drawn for a phone' do
    let!(:south_one) { conversation_in(south, title: 'Sued-Zebra') }

    it 'draws the list alone, and a row leads to the page of the conversation in its organisation' do
      get all_conversations_path(viewport: 'mobile')

      expect(response).to have_http_status(:ok)
      expect(page.at_css('turbo-frame#ticket_pane')).to be_nil
      expect(page.at_css('.layout--lane')).to be_nil
      link = row(south_one).at_css('a')
      expect(link['href']).to eq(organisation_conversation_path(south, south_one, viewport: 'mobile'))
      expect(link['data-controller']).to be_nil
      expect(row(south_one).at_css('[data-conversation-organisation]').text.strip).to eq('Suedhang AG')
    end

    it 'leads an address that names a conversation to its page, and one the reader does not read nowhere' do
      get all_conversations_path(viewport: 'mobile', conversation: south_one.id)
      expect(response).to redirect_to(organisation_conversation_path(south, south_one, viewport: 'mobile'))

      get all_conversations_path(viewport: 'mobile', conversation: SecureRandom.uuid)
      expect(response).to have_http_status(:ok)
      expect(row(south_one)).to be_present
    end

    it 'offers the "+" only where the organisation to write in is clear' do
      get all_conversations_path(viewport: 'mobile')
      expect(page.css('a[data-conversation-new]')).to be_empty

      get all_conversations_path(viewport: 'mobile', org: south.id)
      expect(page.css('a[data-conversation-new]').sole['href']).to eq(new_organisation_conversation_path(south))

      get all_conversations_path(viewport: 'mobile', new: 'conversation', org: south.id)
      expect(response).to redirect_to(new_organisation_conversation_path(south))
    end
  end

  describe 'the navigation above the organisations' do
    def level_rows = page.css('#all_inboxes_nav > ul a').map { |link| link.text.strip }

    it 'names "Alle Nachrichten" between "Alle Mitteilungen" and "Personen", and marks it on this page' do
      get all_conversations_path, params: { locale: 'de' }

      expect(level_rows).to eq(['Übersicht', 'Alle Mitteilungen', 'Alle Nachrichten', 'Personen'])
      current = page.at_css('#all_inboxes_nav a[aria-current="page"]')
      expect(current.text.strip).to eq('Alle Nachrichten')
      expect(current['href']).to eq(all_conversations_path)
      expect(current.at_css('i.bi.bi-chat')).to be_present

      # On another page of the level (the cockpit) the row stands too, unmarked.
      get select_organisation_path, params: { locale: 'en' }
      expect(level_rows).to eq(['Overview', 'All notifications', 'All messages', 'People'])
      expect(page.at_css('#all_inboxes_nav a[aria-current="page"]').text.strip).to eq('Overview')
    end

    it 'has no such row while conversations are on in none of the person\'s organisations' do
      [north, south].each { |organisation| organisation.update!(conversations_enabled: false) }

      get select_organisation_path, params: { locale: 'de' }

      expect(response).to have_http_status(:ok)
      expect(level_rows).to eq(['Übersicht', 'Alle Mitteilungen', 'Personen'])
      expect(page.css(%(a[href="#{all_conversations_path}"]))).to be_empty
    end

    # The phone has no shell above the organisations: its way to this page is a row on
    # the "Mehr" page of an organisation, under the way to the inbox above them.
    it 'has a row on the phone\'s "Mehr" page of an organisation, under "Alle Mitteilungen"' do
      get organisation_mobile_more_path(north), params: { locale: 'de' }

      expect(response).to have_http_status(:ok)
      entries = page.css('[data-all-inboxes-entry="mobile"], [data-all-conversations-entry="mobile"]')
      expect(entries.map { |entry| entry.text.strip }).to eq(['Alle Mitteilungen', 'Alle Nachrichten'])
      expect(entries.last['href']).to eq(all_conversations_path)
      expect(entries.last.at_css('i.bi.bi-chat')).to be_present
      expect(entries.map(&:parent).map(&:parent).uniq.size).to eq(1)
    end

    it 'has no such row on "Mehr" while conversations are on in none of the person\'s organisations, nor with one organisation' do
      [north, south].each { |organisation| organisation.update!(conversations_enabled: false) }
      get organisation_mobile_more_path(north)
      expect(page.at_css('[data-all-inboxes-entry="mobile"]')).to be_present
      expect(page.at_css('[data-all-conversations-entry="mobile"]')).to be_nil

      north.update!(conversations_enabled: true)
      [south, quiet].each { |organisation| Membership.find_by(user: user, organisation: organisation).update!(active: false) }
      get organisation_mobile_more_path(north)
      expect(response).to have_http_status(:ok)
      expect(page.at_css('[data-all-conversations-entry="mobile"]')).to be_nil
    end

    it 'shows no assistant on this page' do
      get all_conversations_path

      expect(page.at_css('[data-controller~="assistant-panel"]')).to be_nil
    end
  end
end
