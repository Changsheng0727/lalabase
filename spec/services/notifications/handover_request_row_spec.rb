# frozen_string_literal: true

require 'rails_helper'

# What:  the request to hand over one's conversations ("Um Übergabe bitten" on the
#        members page) is one inbox row of the member: a system message whose
#        subject is the organisation (Conversations::HandoverRequest). It is the
#        first row whose subject is the organisation, so every surface that draws a
#        row is asked how it draws this one.
# Why:   a surface that reads the subject in its own way names the row wrongly,
#        raises, or leads nowhere. None may name a conversation: the row holds no id
#        of one, and the admin who asked must not learn of any.
# How:   a request of Ada (an admin) to Ben (a member) who takes part in a
#        conversation, the surfaces side by side: both inboxes, the count of the
#        sidebar, the cockpit, the widget of the overview, the card a broadcast
#        draws, the token inbox over REST and MCP, and the address of the row.
RSpec.describe 'The inbox row of a request to hand over', :ci_guard, :conversations_on, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:every_state) { Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all') }

  let!(:ada) { person('Ada', 'Admin', admin_role) }
  let!(:eva) { person('Eva', 'Erst', admin_role) }
  let!(:ben) { person('Ben', 'Berg', member_role) }
  let!(:cleo) { person('Cleo', 'Clausen', member_role) }

  # A conversation Ben takes part in. Its own inbox rows are gone, so a title or an
  # id of it on a page could only come from the request's row.
  let!(:conversation) do
    in_org do
      result = Actors::StartConversation.call(
        organisation: organisation, current_user: eva,
        params: { title: 'Budget-Giraffe', body: 'Bitte prüfen.', recipient_ids: [ben.id] }
      )
      raise result.errors.to_s unless result.success?

      Notification.where(notifiable_type: 'Conversation').delete_all
      result.resource
    end
  end

  before { Prosopite.pause } # the layouts repeat reads that are not this row's
  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def person(first_name, last_name, role)
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org { create(:membership, user: user, organisation: organisation, role: role, active: true) }
    user
  end

  def membership_of(user) = in_org { Membership.find_by!(user_id: user.id, organisation_id: organisation.id) }

  def request_handover(member, by: ada)
    result = Actors::RequestConversationHandover.call(membership: membership_of(member), current_user: by)
    raise result.errors.to_s unless result.success?

    in_org { Notification.where(recipient_id: member.id, actor_id: by.id, notifiable_type: 'Organisation').sole }
  end

  def html = Nokogiri::HTML5(response.body)
  def words(locale = :de) = I18n.t('views.organisations.notifications.handover_request', locale: locale)
  def listed_row(doc, row) = doc.at_css(%(.inbox-row[data-notification-id="#{row.id}"]))
  def meta_of(doc, row) = listed_row(doc, row).at_css('.inbox-row__meta-text').text.squish
  def title_of(doc, row) = listed_row(doc, row).at_css('.inbox-row__title').text.squish
  def state_of(row) = ActsAsTenant.without_tenant { Notification.find(row.id).state }
  def handover_list = organisation_conversations_path(organisation, handover: 1)

  def names_no_conversation(body)
    expect(body).not_to include('Budget-Giraffe')
    expect(body).not_to include(conversation.id)
  end

  def token_headers(user)
    token = build(:personal_access_token, user: user, organisations: [organisation], read_only: true)
    token.token_hash = nil
    token.token_prefix = nil
    token.generate_token!
    { 'Authorization' => "Bearer #{token.token}" }
  end

  describe 'the two inboxes' do
    it 'list the row in the inbox of the organisation with the words of the request, in German and English' do
      row = request_handover(ben)
      sign_in ben

      get organisation_notifications_path(organisation, state_filters: every_state)
      expect(response).to have_http_status(:ok)
      expect(meta_of(html, row)).to eq("Ada Admin #{words}")
      expect(title_of(html, row)).to eq('Nord GmbH') # titled by its subject, as every row is
      names_no_conversation(response.body)

      get organisation_notifications_path(organisation, state_filters: every_state, locale: 'en')
      expect(meta_of(html, row)).to eq("Ada Admin #{words(:en)}")
      expect(words(:en)).to eq('asks you to hand over your conversations')
      expect(words).to eq('bittet dich, deine Konversationen zu übergeben')
    end

    it 'list the row in the inbox above the organisations with the same words', :real_transactions do
      row = request_handover(ben)
      second = create(:organisation, name: 'Süd GmbH')
      ActsAsTenant.with_tenant(second) do
        create(:membership, user: ben, organisation: second, role: create(:role, organisation: second), active: true)
      end
      sign_in ben

      get all_inboxes_path(state_filters: every_state)

      expect(response).to have_http_status(:ok)
      expect(meta_of(html, row)).to end_with("Ada Admin #{words}")
      names_no_conversation(response.body)
    end

    it 'is no row that is listed elsewhere, and counts in the number of the sidebar' do
      row = request_handover(ben)

      expect(Inbox::ListedElsewhere.row?(row)).to be false
      expect(in_org { ben.unread_notifications_count(organisation) }).to eq(1)
    end

    it 'goes to the member alone: the other member, the admin who asked and another admin do not list it' do
      row = request_handover(ben)

      [cleo, ada, eva].each do |user|
        sign_in user
        get organisation_notifications_path(organisation, state_filters: every_state)
        expect(response).to have_http_status(:ok)
        expect(listed_row(html, row)).to be_nil, "#{user.first_name} lists the row"
        expect(in_org { Pundit.policy!(user, row).show? }).to be(false)
      end
      sign_in ben
      get organisation_notifications_path(organisation, state_filters: every_state)
      expect(listed_row(html, row)).to be_present
    end
  end

  describe 'the cockpit' do
    it 'draws the row without raising and names no conversation' do
      row = request_handover(ben)
      sign_in ben

      get select_organisation_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(open_organisation_notification_path(organisation, row))
      names_no_conversation(response.body)
    end
  end

  describe 'the widget of the overview and the card of a broadcast', type: :component do
    it 'the widget leads to the handover list and names no conversation' do
      row = request_handover(ben)
      in_org do
        render_inline(Overview::RecentNotificationsComponent.new(organisation: organisation, user: ben,
                                                                 briefing: instance_double(Dashboard::DailyBriefing)))
      end

      expect(rendered_content).to include(handover_list.gsub('&', '&amp;'))
      expect(rendered_content).not_to include('Budget-Giraffe')
      expect(row).to be_persisted
    end

    it 'the card leads to the address of the row and names no conversation' do
      row = request_handover(ben)
      in_org { render_inline(NeoNotificationCardComponent.new(notification: row)) }

      expect(rendered_content).to include(open_organisation_notification_path(organisation, row))
      expect(rendered_content).not_to include('Budget-Giraffe')
      expect(rendered_content).not_to include(conversation.id)
    end
  end

  describe 'the token inbox' do
    it 'names the request over REST with the words of the row and nothing of a conversation' do
      row = request_handover(ben)

      get '/api/v1/notifications', params: { status: 'all' }, headers: token_headers(ben)

      expect(response).to have_http_status(:ok)
      entry = response.parsed_body.fetch('data').find { |item| item['id'] == row.id }
      expect(entry.dig('line', 'text')).to eq("Ada Admin #{words}")
      expect(entry['notifiable']).to include('type' => 'Organisation', 'id' => organisation.id)
      names_no_conversation(response.body)
    end

    it 'names the request over MCP with the words of the row and nothing of a conversation' do
      row = request_handover(ben)

      post '/api/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/call',
                                 params: { name: 'list_notifications', arguments: { status: 'all' } } }.to_json,
                       headers: token_headers(ben).merge('CONTENT_TYPE' => 'application/json')

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(row.id)
      expect(response.body).to include("Ada Admin #{words}")
      names_no_conversation(response.body)
    end

    it 'gives the row to nobody but the member' do
      row = request_handover(ben)

      get '/api/v1/notifications', params: { status: 'all' }, headers: token_headers(cleo)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch('data').pluck('id')).not_to include(row.id)
      get '/api/v1/notifications', params: { status: 'all' }, headers: token_headers(ben)
      expect(response.parsed_body.fetch('data').pluck('id')).to include(row.id)
    end
  end

  describe 'the address of the row' do
    it 'leads to the handover list and reads every request of the organisation, not another row' do
      first = request_handover(ben)
      second = request_handover(ben, by: eva)
      project = in_org { create(:project, organisation: organisation) }
      unrelated = unread_ticket_rows(recipient: ben, project: project, count: 1).sole
      sign_in ben

      get open_organisation_notification_path(organisation, first)

      expect(response).to have_http_status(:see_other)
      target = URI(response.location)
      expect(target.path).to eq(organisation_conversations_path(organisation))
      expect(Rack::Utils.parse_query(target.query)).to include('handover' => '1')
      expect([state_of(first), state_of(second)]).to eq(%w[read read])
      expect(state_of(unrelated)).to eq('queued')
      follow_redirect!
      expect(response).to have_http_status(:ok)
    end

    it 'where conversations are off: the row is a system message that leads to the start of the organisation' do
      row = request_handover(ben)
      switch_conversations(on: false)
      sign_in ben

      get organisation_notifications_path(organisation, state_filters: every_state)
      expect(response).to have_http_status(:ok)
      expect(meta_of(html, row)).to eq("Ada Admin #{I18n.t('views.organisations.notifications.event_short.system_message')}")
      expect(response.body).not_to include(words)

      get open_organisation_notification_path(organisation, row)
      expect(response).to have_http_status(:see_other)
      expect(URI(response.location).path).to eq(organisation_root_path(organisation_id: organisation.id))
      expect(state_of(row)).to eq('read')
      follow_redirect!
      expect(response).to have_http_status(:ok)
    end
  end

  # Asked per row, on surfaces that may not preload the organisation: while the
  # switch of the instance answers, the organisation of the row is not read.
  it 'reads no organisation of the row while the switch of the instance is on' do
    row = ActsAsTenant.without_tenant { Notification.find(request_handover(ben).id) }

    expect(Conversations::HandoverRequest.on?(row)).to be true
    expect(row.association(:organisation)).not_to be_loaded
  end

  it 'sends no mail' do
    expect(EmailDeliveryJob).not_to receive(:perform_later)

    row = request_handover(ben)

    expect(row).to be_persisted
    expect(in_org { EmailLog.count }).to eq(0)
  end
end
