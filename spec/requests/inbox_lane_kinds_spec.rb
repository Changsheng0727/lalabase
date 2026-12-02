# frozen_string_literal: true

require 'rails_helper'

# What: the lane of an organisation's inbox for a row that is not about a ticket. A row about
#       a project reports one of its events, and Inbox::LaneKind says what the lane shows for
#       it: a note in a nested frame drawn by the note's own controller, a card for an event
#       without a display (a new member) or with a deleted object, and the old notice for a
#       subject the lane does not know.
# Why:  until S4 every such row left the page for the project, whatever it was about. The
#       lane now shows what belongs to another area, so this file pins who decides: the row is
#       there by the rule of the notifications (the area of the EVENT), the object by its own
#       policy, asked before anything of it is drawn; the inbox renders nothing of a note
#       itself. Also pinned: "what was new" names every event of a project row and none of an
#       area the person may not read, and the head of an open note or card row gets its new
#       buttons like a ticket's. Plan: cross_org_inbox_s4_plan.md §5.
RSpec.describe 'The lane of the inbox for the kinds of things', :ci_guard, type: :request do
  before { Prosopite.pause } # pre-existing N+1 in the render path
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:user) { create(:user, first_name: 'Lea', last_name: 'Leser') }
  let(:colleague) { create(:user, first_name: 'Kai', last_name: 'Kollege') }
  let(:role) { create(:admin_role, organisation: organisation) }
  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
  end
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Portal') } }
  let(:note) do
    ActsAsTenant.with_tenant(organisation) do
      create(:note, project: project, organisation: organisation, creator: colleague, title: 'Protokoll Kickoff')
    end
  end
  let(:frame) { { 'Turbo-Frame' => 'ticket_pane' } }

  before do
    sign_in user
    ActsAsTenant.current_tenant = organisation
  end

  after { ActsAsTenant.current_tenant = nil }

  def event_row(action, **options)
    project_event_row(organisation, project, action, recipient: user, actor: colleague, **options)
  end

  def note_row(**options)
    event_row('note_created', secondary: note, parameters: { 'note_title' => note.title }, **options)
  end

  def lane(notification, **query)
    get organisation_notifications_path(organisation, state_filters: %w[read unread], notification: notification.id, **query),
        headers: frame
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def words(key)
    I18n.t("views.organisations.notifications.actions.#{key}")
  end

  def note_page
    organisation_project_note_path(organisation, project, note)
  end

  describe 'a row about a new note' do
    let!(:row) { note_row }

    it 'answers the chrome of the lane and a frame that loads the note from its own controller' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(response.body).not_to include('<html', 'id="inbox_master_list"')
      # The chrome: the project, the actions on the notification, the way out, the read timer.
      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      expect(pane.css('#inbox_pane_status_pills button').map { |button| button.text.squish })
        .to eq([words(:mark_read), words(:archive)])
      expect(pane.css('[data-lane-close]').size).to eq(1)
      timer = pane.at_css('[data-controller="pane-mark-read-delay"]')
      expect(timer['data-pane-mark-read-delay-url-value']).to eq(mark_read_organisation_notification_path(organisation, row))

      # The body: one frame with the note's own frame address, and nothing of the note itself.
      inner = pane.at_css('turbo-frame#ticket_display_frame')
      path, query = inner['src'].split('?')
      expect(path).to eq(note_page)
      expect(Rack::Utils.parse_query(query)).to eq('frame' => 'content', 'frame_id' => 'ticket_display_frame')
      expect(inner.children.text.strip).to eq('')
      expect(pane.at_css('.note-content')).to be_nil
      expect(pane.at_css('[data-inbox-event-card]')).to be_nil
    end

    it 'links the head to the page of the note, in its own words' do
      link = lane(row).at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')

      expect(link['href']).to eq(note_page)
      expect(link['target']).to eq('_top')
      expect(link.text.squish).to eq(I18n.t('views.organisations.notifications.pane.open_full_view_of.note'))
    end

    it 'draws no read timer for a row that is read' do
      row.update!(state: :read, read_at: Time.current)
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_present
      expect(pane.at_css('[data-controller="pane-mark-read-delay"]')).to be_nil
    end

    it 'marks the open row in the list and keeps its title' do
      stream = lane(row).at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      redrawn = Nokogiri::HTML.fragment(stream.at_css('template').inner_html)

      expect(redrawn.at_css('.inbox-row')['class']).to include('selected-row')
      expect(redrawn.at_css('.inbox-row__title').text).to eq('Protokoll Kickoff')
    end

    it 'keeps the project as the title of the open row when the row is a bundle in the list' do
      event_row('member_added', parameters: { 'user_name' => 'Kai Kollege' }, created_at: 2.hours.ago)
      stream = lane(row).at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      redrawn = Nokogiri::HTML.fragment(stream.at_css('template').inner_html)

      expect(redrawn.at_css('.inbox-row__title').text).to eq('Portal')
    end

    # Review S4a round 1: the bundle of the open row is the bundle of the LIST the address
    # names. Narrowed to one type, the row stands for one event although the project has two.
    it 'keeps the title of the note on the open row when the list is narrowed to its one event' do
      event_row('member_added', parameters: { 'user_name' => 'Kai Kollege' }, created_at: 2.hours.ago)
      row.update!(event_type: 'document_added')

      narrowed = lane(row, event_type: 'document_added')
      stream = narrowed.at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      expect(Nokogiri::HTML.fragment(stream.at_css('template').inner_html).at_css('.inbox-row__title').text)
        .to eq('Protokoll Kickoff')

      whole = lane(row)
      stream = whole.at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      expect(Nokogiri::HTML.fragment(stream.at_css('template').inner_html).at_css('.inbox-row__title').text).to eq('Portal')
    end

    it 'answers the unauthorized pane when the policy of the note refuses, in the words of a note' do
      # No real state reaches this: the row is visible by the notes area of the note's
      # project, which is what NotePolicy#show? asks too. The refusal is therefore stubbed at
      # the policy, and the example proves the loader asks it before anything is drawn.
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      allow_any_instance_of(NotePolicy).to receive(:show?).and_return(false)

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(controller.instance_variable_get(:@pane_state)).to eq(:unauthorized)
      expect(pane.at_css('.inbox-lane-notice__title').text)
        .to eq(I18n.t('views.organisations.notifications.pane.unauthorized_title_of.note'))
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(response.body).not_to include(note_page)
    end

    it 'answers the gone card and no frame once the note is deleted' do
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      ActsAsTenant.with_tenant(organisation) { note.destroy! }

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="gone"]')
      expect(card.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.event_card.gone.title'))
      expect(card.at_css('.inbox-lane-notice__body').text).to include('Kai Kollege', 'Protokoll Kickoff')
      expect(card.css('a').map { |a| a['href'] }).to eq([organisation_project_path(organisation, project)])
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      # The chrome stays: the row can still be read and archived.
      expect(pane.css('#inbox_pane_status_pills button').size).to eq(2)
      expect(pane.at_css('#inbox_pane_status_pills a')).to be_nil
    end

    it 'answers the gone card when the activity of the event is gone (retention)' do
      lost = event_row('note_created', parameters: { 'note_title' => 'Altes Protokoll' }, activity: false)

      pane = lane(lost).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('[data-inbox-event-card="gone"]')).to be_present
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end
  end

  # S4b: the document is the second kind with a display of its own.
  describe 'a row about a new document' do
    let(:document) { titled_document(organisation, project, 'Angebot', creator: colleague) }
    let!(:row) { event_row('document_created', secondary: document, parameters: { 'document_title' => 'Angebot' }) }

    def document_page
      organisation_project_document_path(organisation, project, document)
    end

    it 'answers the chrome of the lane and a frame that loads the document from its own controller' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      expect(pane.css('#inbox_pane_status_pills button').map { |button| button.text.squish })
        .to eq([words(:mark_read), words(:archive)])
      inner = pane.at_css('turbo-frame#ticket_display_frame')
      path, query = inner['src'].split('?')
      expect(path).to eq(document_page)
      expect(Rack::Utils.parse_query(query)).to eq('frame' => 'content', 'frame_id' => 'ticket_display_frame')
      expect(inner.children.text.strip).to eq('')
      expect(pane.at_css('.document-content')).to be_nil
      expect(pane.at_css('[data-inbox-event-card]')).to be_nil
    end

    it 'restores a preview through the document controller' do
      version = document.current_version
      inner = lane(row, preview: version.id).at_css('turbo-frame#ticket_display_frame')
      expect(inner['src']).to eq(preview_organisation_project_document_path(
                                   organisation, project, document, version_id: version.id, frame: 'content', frame_id: 'ticket_display_frame'
                                 ))
      get inner['src'], headers: { 'Turbo-Frame' => 'ticket_display_frame' }
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css('.document-preview [data-lane-title]').text).to include('angebot.txt')
    end

    it 'ignores a preview belonging to another document and malformed preview values' do
      other = titled_document(organisation, project, 'Andere Datei', creator: colleague)
      [other.current_version_id, SecureRandom.uuid, { id: document.current_version_id }].each do |preview|
        inner = lane(row, preview: preview).at_css('turbo-frame#ticket_display_frame')
        expect(inner['src']).to eq(organisation_project_document_path(
                                     organisation, project, document, frame: 'content', frame_id: 'ticket_display_frame'
                                   ))
      end
    end

    it 'links the head to the page of the document, in its own words' do
      link = lane(row).at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')

      expect(link['href']).to eq(document_page)
      expect(link.text.squish).to eq(I18n.t('views.organisations.notifications.pane.open_full_view_of.document'))
    end

    # Probes B15 to B17 (S4b): the words of a document are its own, in both languages. Literal
    # texts on purpose: a comparison with I18n.t would follow a copy of the note's text.
    it 'has its own words for the link and the refusal, in German and in English' do
      texts = %i[de en].index_with do |locale|
        %w[open_full_view_of unauthorized_title_of].map do |key|
          I18n.t("views.organisations.notifications.pane.#{key}.document", locale: locale, fallback: false, raise: true)
        end
      end

      expect(texts).to eq(de: ['Datei öffnen', 'Kein Zugriff auf diese Datei'], en: ['Open file', 'No access to this file'])
    end

    it 'shows the title of the document on the row of the list' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread])

      title = Nokogiri::HTML(response.body).at_css(".inbox-row[data-notification-id='#{row.id}'] .inbox-row__title")
      expect(title.text).to eq('Angebot')
    end

    it 'answers the gone card and no frame once the document is deleted' do
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      delete_document(organisation, document, by: colleague)

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="gone"]')
      expect(card.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.event_card.gone.title'))
      expect(card.at_css('.inbox-lane-notice__body').text)
        .to include("Kai Kollege #{I18n.t('views.organisations.notifications.pane.event_card.document_created.what')}", 'Angebot')
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(response.body).not_to include(document_page)
    end

    it 'answers the unauthorized pane when the policy of the document refuses, in the words of a document' do
      # Stubbed, as for the note: the row and the document ask the same area of the same project.
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      allow_any_instance_of(DocumentPolicy).to receive(:show?).and_return(false)

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('.inbox-lane-notice__title').text)
        .to eq(I18n.t('views.organisations.notifications.pane.unauthorized_title_of.document'))
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(response.body).not_to include(document_page)
    end
  end

  describe 'a row about a new member' do
    let!(:row) { event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }) }

    it 'answers the card: who did what, the name from the payload and one link' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="member_added"]')
      expect(card.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.event_card.member_added.title'))
      body = card.at_css('.inbox-lane-notice__body').text
      expect(body).to include("Kai Kollege #{I18n.t('views.organisations.notifications.pane.event_card.member_added.what')}", 'Mia Neu')
      expect(card.css('a').map { |a| [a['href'], a['target']] }).to eq([[organisation_project_path(organisation, project), '_top']])

      # In the chrome of the lane, with the actions on the notification and no link of the head.
      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      expect(pane.css('#inbox_pane_status_pills button').map { |button| button.text.squish })
        .to eq([words(:mark_read), words(:archive)])
      expect(pane.at_css('#inbox_pane_status_pills a')).to be_nil
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(pane.at_css('[data-controller="pane-mark-read-delay"]')).to be_present
    end

    it 'gives an event nobody has worded the default card, with the project in its title' do
      bulk = event_row('tickets_bulk_changed', parameters: { 'count' => 3 }, event_type: 'tickets_bulk_changed')

      card = lane(bulk).at_css('[data-inbox-event-card="default"]')

      expect(card.at_css('.inbox-lane-notice__title').text)
        .to eq(I18n.t('views.organisations.notifications.pane.event_card.default.title', project: 'Portal'))
      expect(card.css('a').map { |a| a['href'] }).to eq([organisation_project_path(organisation, project)])
    end

    it 'links the card of a new meeting to the meeting, which has no display in the lane yet' do
      meeting = ActsAsTenant.with_tenant(organisation) { create(:meeting, project: project, organisation: organisation, title: 'Kickoff') }
      row = event_row('meeting_created', secondary: meeting, parameters: { 'meeting_title' => 'Kickoff' })

      card = lane(row).at_css('[data-inbox-event-card="meeting_created"]')

      expect(card.at_css('.inbox-lane-notice__body').text).to include('Kickoff')
      expect(card.css('a').map { |a| [a['href'], a.text.squish] })
        .to eq([[organisation_project_meeting_path(organisation, project, meeting),
                 I18n.t('views.organisations.notifications.pane.event_card.links.meeting')]])
    end
  end

  describe 'a row about a subject without an entry' do
    it 'answers the notice with the link to the full view, as before' do
      person = ActsAsTenant.with_tenant(organisation) { create(:person, organisation: organisation) }
      row = ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: user, organisation: organisation, notifiable: person, channel: 'in_app', state: :delivered)
      end

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(controller.instance_variable_get(:@pane_state)).to eq(:non_ticket)
      expect(pane.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.non_ticket_title'))
      expect(pane.at_css('a.inbox-lane-notice__link')['href']).to start_with(open_organisation_notification_path(organisation, row))
      expect(pane.at_css('#inbox_pane_status_pills')).to be_nil
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end
  end

  # A row about a conversation: the lane does not know the subject and answers
  # the notice, and neither the list nor the lane names the conversation's title
  # (that is for the people in it) or links to the conversation.
  describe 'a row about a conversation' do
    it 'answers the notice and draws the list without the title and without a link to the conversation' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      expect(row).to be_persisted
      expect(row.notifiable).to eq(conversation)
      expect(conversation.title).to eq('Budget Nord GmbH')

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(controller.instance_variable_get(:@pane_state)).to eq(:non_ticket)
      expect(pane.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.non_ticket_title'))
      expect(pane.at_css('a.inbox-lane-notice__link')['href']).to start_with(open_organisation_notification_path(organisation, row))
      expect_no_trace_of_conversation(pane.to_html, conversation)

      get organisation_notifications_path(organisation, state_filters: %w[read unread], notification: row.id)
      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      label = I18n.t('views.organisations.notifications.event_short.conversation_posted')

      expect(page.at_css("[data-notification-id='#{row.id}'] .inbox-row__title").text.strip).to eq(label)
      expect_no_trace_of_conversation(response.body, conversation)
    end
  end

  # Switched on, a row about a conversation opens the conversation in the lane: found by the
  # row's type, loaded through the read rule under the organisation, drawn by the
  # conversation's own controller in the frame the lane holds. Every refusal is the missing
  # lane, and each example first shows the row is there.
  describe 'a row about a conversation, switched on', :conversations_on do
    let(:lane_frame) { 'turbo-frame#ticket_pane' }

    def conversation_frame_path(conversation)
      organisation_conversation_path(organisation, conversation, frame: 'content', frame_id: 'ticket_display_frame')
    end

    def colleague_membership_user_id
      ActsAsTenant.with_tenant(organisation) { create(:membership, user: colleague, organisation: organisation, active: true) }
      colleague.id
    end

    def missing?(answer)
      answer.at_css("#{lane_frame} .inbox-lane-notice__title")&.text == I18n.t('views.organisations.notifications.pane.missing_title')
    end

    it 'opens the conversation in the frame, names the organisation and draws no read timer' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      pane = lane(row).at_css(lane_frame)

      expect(controller.instance_variable_get(:@pane_state)).to eq(:kind)
      expect(pane.at_css('turbo-frame#ticket_display_frame')['src']).to eq(conversation_frame_path(conversation))
      expect(pane.at_css('.inbox-lane-head__project').text.strip).to eq('Nord GmbH')
      expect(pane.at_css('a.inbox-lane-actions__open')['href']).to eq(organisation_conversation_path(organisation, conversation))
      expect(pane.at_css('a.inbox-lane-actions__open').text).to include(I18n.t('views.organisations.notifications.pane.open_full_view_of.conversation'))
      expect(pane.at_css('#inbox_pane_status_pills')).to be_present
      expect(pane.at_css('[data-controller~="pane-mark-read-delay"]')).to be_nil
      expect(pane.at_css('.inbox-new-activity')).to be_nil
      # The open row, drawn again at the top of the lane's answer, names the conversation.
      redrawn = lane(row).at_css(%(turbo-stream[action="replace"][target="notification_#{row.id}"] template))
      expect(redrawn.at_css('.inbox-row__title').text.strip).to eq(conversation.title)
      expect(redrawn.to_html).not_to include(conversation.id)
    end

    it 'answers the missing lane to a participant whose participation ended, after the row was open' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present

      ActsAsTenant.with_tenant(organisation) { ConversationParticipant.where(conversation: conversation, user: user).delete_all }

      expect(Notification.exists?(row.id)).to be(true)
      expect(missing?(lane(row))).to be(true)
      expect(response.body).not_to include(conversation.id)
    end

    it 'answers the missing lane to a deactivated member, after the row was open' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present

      # Deactivated in this organisation, still active in another, so the request reaches
      # the inbox of this one only through the organisation's own door.
      ActsAsTenant.with_tenant(organisation) { membership.update!(active: false) }
      get organisation_notifications_path(organisation, state_filters: %w[read unread], notification: row.id), headers: frame

      expect(response.body).not_to include(conversation.id)
      expect(response.body).not_to include('ticket_display_frame')
    end

    it 'answers the missing lane to an account admin who does not take part, for a row that exists' do
      _own_row, conversation = conversation_notification_row(organisation: organisation, recipient: colleague, author: colleague)
      foreign = ActsAsTenant.with_tenant(organisation) do
        Notification.create!(organisation: organisation, recipient: user, actor: colleague, notifiable: conversation,
                             project: nil, event_type: 'conversation_posted', channel: 'in_app', priority: 'normal', score: 30,
                             group_count: 1, first_event_at: Time.current, happened_at: Time.current, last_event_at: Time.current,
                             payload: { 'post_ids' => [] }, group_key: "conversation:#{conversation.id}:probe",
                             dedupe_fingerprint: SecureRandom.hex(16))
      end
      expect(Notification.exists?(foreign.id)).to be(true)

      expect(missing?(lane(foreign))).to be(true)
      expect(response.body).not_to include(conversation.id)
    end

    it 'opens the own conversation without a row through ?conversation=' do
      _row, conversation = conversation_notification_row(organisation: organisation, recipient: colleague, author: user)
      expect(Notification.where(recipient: user, notifiable_id: conversation.id)).to be_empty

      get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: conversation.id), headers: frame
      pane = Nokogiri::HTML(response.body).at_css(lane_frame)

      expect(pane.at_css('turbo-frame#ticket_display_frame')['src']).to eq(conversation_frame_path(conversation))
      expect(pane.at_css('.inbox-lane-head__project').text.strip).to eq('Nord GmbH')
      expect(pane.at_css('a.inbox-lane-actions__open')['href']).to eq(organisation_conversation_path(organisation, conversation))
      expect(pane.at_css('#inbox_pane_status_pills')).to be_nil
    end

    it 'answers ?conversation= of somebody else and of nothing with the missing lane' do
      _row, conversation = conversation_notification_row(organisation: organisation, recipient: colleague, author: colleague)
      expect(Conversation.visible_to(colleague).exists?(conversation.id)).to be(true)

      [conversation.id, 'no-uuid', SecureRandom.uuid].each do |id|
        get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: id), headers: frame
        expect(missing?(Nokogiri::HTML(response.body))).to be(true), id
        expect(response.body).not_to include(conversation.id)
      end
    end

    it 'shows the row, not ?conversation=, when the address names both' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      _other_row, other = conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: 'Zweite')

      get organisation_notifications_path(organisation, state_filters: %w[read unread], notification: row.id, conversation: other.id),
          headers: frame

      src = Nokogiri::HTML(response.body).at_css('turbo-frame#ticket_display_frame')['src']
      expect(src).to eq(conversation_frame_path(conversation))
    end

    it 'answers what it answered before once conversations are switched off' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present

      switch_conversations(on: false)
      pane = lane(row).at_css(lane_frame)

      expect(controller.instance_variable_get(:@pane_state)).to eq(:non_ticket)
      expect_no_trace_of_conversation(pane.to_html, conversation)
      get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: conversation.id), headers: frame
      expect(missing?(Nokogiri::HTML(response.body))).to be(true)
    end

    it 'names each conversation row of the list by its conversation, with as many statements for ten rows as for two' do
      list = lambda do
        capture_sql { get organisation_notifications_path(organisation, state_filters: %w[read unread], view_mode: 'chronological') }.size
      end
      rows = Array.new(2) { |n| conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: "Gespraech #{n}").first }
      list.call # warm-up
      with_two = list.call
      titles = Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }
      expect(titles).to include('Gespraech 0', 'Gespraech 1')

      rows += Array.new(8) { |n| conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: "Gespraech #{n + 2}").first }
      with_ten = list.call

      expect(Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech 9')
      expect(rows.size).to eq(10)
      expect(with_ten).to eq(with_two)
      rows.each { |row| expect(response.body).not_to include(row.notifiable_id) }
    end

    it 'draws the form that starts a conversation for ?new=conversation, "In" this organisation as plain text' do
      colleague_id = colleague_membership_user_id
      get organisation_notifications_path(organisation, state_filters: %w[read unread], new: 'conversation'), headers: frame
      pane = Nokogiri::HTML(response.body).at_css(lane_frame)

      expect(controller.instance_variable_get(:@pane_state)).to eq(:compose)
      expect(pane.at_css('.inbox-lane-head__project').text.strip).to eq(I18n.t('views.organisations.notifications.pane.compose_title'))
      form = pane.at_css('form#new_conversation_form')
      expect(form['action']).to eq(organisation_conversations_path(organisation))
      expect(form.at_css('input[name="lane"]')['value']).to eq('organisation')
      expect(form.at_css('[data-conversation-in]').text).to eq('Nord GmbH')
      expect(form.at_css('select#conversation_in')).to be_nil
      expect(form.css('turbo-frame#conversation_recipients input[name="conversation[recipient_ids][]"]').map { |box| box['value'] }).to include(colleague_id)
      expect(form.at_css('textarea#conversation_body[data-lane-draft]')).to be_present
      # Review round 5 (finding 3): a typed title is a draft as well.
      expect(form.at_css('input#conversation_title[data-lane-draft]')).to be_present
      expect(form.at_css('button[type="submit"]')['disabled']).to be_nil
    end

    it 'answers ?new=conversation with the missing lane for a person the policy does not let start one' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread], new: 'conversation'), headers: frame
      expect(Nokogiri::HTML(response.body).at_css('form#new_conversation_form')).to be_present

      allow_any_instance_of(ConversationPolicy).to receive(:create?).and_return(false)
      get organisation_notifications_path(organisation, state_filters: %w[read unread], new: 'conversation'), headers: frame

      expect(missing?(Nokogiri::HTML(response.body))).to be(true)
    end

    it 'carries the list state in the form of the lane and keeps the lane in the address of the search' do
      get organisation_notifications_path(organisation, state_filters: %w[unread], view_mode: 'chronological', new: 'conversation'),
          headers: frame
      form = Nokogiri::HTML(response.body).at_css('form#new_conversation_form')
      expect(form.css('input[name="list[state_filters][]"]').map { |field| field['value'] }).to eq(%w[unread])
      expect(form.at_css('input[name="list[view_mode]"]')['value']).to eq('chronological')

      _row, conversation = conversation_notification_row(organisation: organisation, recipient: colleague, author: user)
      get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: conversation.id)
      search = Nokogiri::HTML(response.body).at_css('form.inbox-search')
      expect(search.at_css('input[name="conversation"]')['value']).to eq(conversation.id)
      get organisation_notifications_path(organisation, state_filters: %w[read unread], new: 'conversation')
      expect(Nokogiri::HTML(response.body).at_css('form.inbox-search input[name="new"]')['value']).to eq('conversation')

      switch_conversations(on: false)
      get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: conversation.id, new: 'conversation')
      search = Nokogiri::HTML(response.body).at_css('form.inbox-search')
      expect(search.at_css('input[name="conversation"], input[name="new"]')).to be_nil
    end

    it 'answers ?new=conversation with the missing lane while conversations are switched off' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread], new: 'conversation'), headers: frame
      expect(Nokogiri::HTML(response.body).at_css('form#new_conversation_form')).to be_present

      switch_conversations(on: false)
      get organisation_notifications_path(organisation, state_filters: %w[read unread], new: 'conversation'), headers: frame

      expect(missing?(Nokogiri::HTML(response.body))).to be(true)
      expect(response.body).not_to include('new_conversation_form')
    end

    it 'lets the lane ask for its row once the conversation booked its read, and the page guard a draft' do
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      content = lane(row).at_css('turbo-frame#ticket_pane .inbox-lane-content')
      expect(content['data-controller']).to eq('inbox-row-refresh')
      expect(content['data-action']).to eq('conversation-read:read->inbox-row-refresh#refresh')
      address = URI(content['data-inbox-row-refresh-url-value'])
      expect(address.path).to eq(row_organisation_notification_path(organisation, row))
      expect(Rack::Utils.parse_nested_query(address.query)).to include('state_filters' => %w[read unread])

      get organisation_notifications_path(organisation, state_filters: %w[read unread])
      page = Nokogiri::HTML(response.body).at_css('.inbox-page')
      expect(page['data-controller'].split).to include('lane-draft-guard')
      expect(page['data-lane-draft-guard-question-value']).to eq(I18n.t('views.organisations.notifications.pane.discard_draft'))

      lane_params = JSON.parse(page['data-lane-params'])
      expect(lane_params).to include('selection' => %w[notification conversation], 'form' => %w[new])

      switch_conversations(on: false)
      get organisation_notifications_path(organisation, state_filters: %w[read unread])
      page = Nokogiri::HTML(response.body).at_css('.inbox-page')
      expect(page['data-controller'].split).not_to include('lane-draft-guard')
      expect(JSON.parse(page['data-lane-params'])).to include('selection' => %w[notification], 'form' => [])
    end

    # Review of PR 308 (finding 4): the read of a conversation in the lane redraws what the 5 s
    # timer of another row redraws (update.turbo_stream.erb): the list through the presenter,
    # the count at "Ungelesen" and the head of the lane. The row alone left the count and the
    # head unread, and kept a read row in the view of the unread.
    it 'draws the list again as a stream, with the count and the head of the lane, and changes nothing' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      before = row.reload.attributes

      get row_organisation_notification_path(organisation, row, state_filters: %w[read unread]),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/vnd.turbo-stream.html')
      answer = Nokogiri::HTML(response.body)
      list = answer.at_css('turbo-stream[action="replace"][target="inbox_master_list"] template')
      expect(list.at_css("[data-notification-id='#{row.id}'] .inbox-row__title").text.strip).to eq(conversation.title)
      expect(list.at_css("[data-notification-id='#{row.id}']")['class']).to include('selected-row')
      expect(answer.at_css('turbo-stream[action="replace"][target="inbox_unread_count"] template #inbox_unread_count').text.strip).to eq('1')
      head = answer.at_css('turbo-stream[action="replace"][targets] template #inbox_pane_status_pills')
      expect(head).to be_present
      # Review round 6 (finding 3): the head drawn again keeps its way to the conversation.
      expect(head.at_css('a.inbox-lane-actions__open')['href']).to eq(organisation_conversation_path(organisation, conversation))
      expect(row.reload.attributes).to eq(before)
      expect(list.to_html).not_to include(conversation.id)
    end

    it 'retains all already-loaded list pages after reading a conversation' do
      stub_const('Inbox::MasterListPresenter::PAGE_SIZE', 2)
      rows = Array.new(3) do |index|
        conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: "Conversation #{index}").first
      end
      rows.last.update!(state: :read, read_at: Time.current)
      get row_organisation_notification_path(organisation, rows.last, state_filters: %w[read unread], view_mode: 'chronological', page: 1, through_page: 2),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
      expect(response).to have_http_status(:ok)
      answer = Nokogiri::HTML(response.body)
      list = answer.at_css('turbo-stream[target="inbox_master_list"] template')
      expect(list.css('[data-notification-item]').pluck('data-notification-item')).to match_array(rows.map(&:id))
      scroller = list.at_css('#inbox_master_list')
      expect(scroller['data-neo-endless-scroll-first-page-value']).to eq('1')
      expect(scroller['data-neo-endless-scroll-page-value']).to eq('2')
      expect(list.at_css(".inbox-row[data-notification-id='#{rows.last.id}']")['class']).not_to include('inbox-row--unread')
      expect(answer.at_css('#inbox_unread_count').text.strip).to eq('2')
      head_stream = answer.at_css('turbo-stream[targets]')
      expect(head_stream['targets']).to eq("#inbox_pane_status_pills[data-notification-id='#{rows.last.id}']")
    end

    it 'takes a row that turned read out of the view of the unread, and the count and the head follow' do
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      other, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: 'Zweite')
      row.update!(state: :read, read_at: Time.current)

      get row_organisation_notification_path(organisation, row, state_filters: %w[unread]),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      answer = Nokogiri::HTML(response.body)
      list = answer.at_css('turbo-stream[action="replace"][target="inbox_master_list"] template')
      expect(list.at_css("[data-notification-id='#{row.id}']")).to be_nil
      expect(list.at_css("[data-notification-id='#{other.id}']")).to be_present
      expect(answer.at_css('turbo-stream[target="inbox_unread_count"] template #inbox_unread_count').text.strip).to eq('1')
      head = answer.at_css('turbo-stream[targets] template #inbox_pane_status_pills')
      expect(head.text).to include(words(:mark_unread))
      expect(head.text).not_to include(words(:mark_read))
    end

    # Review of PR 308 (finding 10): what the list says of its conversation rows is read where a
    # list is drawn, never for a request that builds the list and draws none (the lane, JSON).
    it 'reads what the list says of its conversations only where a list is drawn' do
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: 'Zweite')
      allow(Conversations::RowFacts).to receive(:call).and_call_original

      lane(row, view_mode: 'chronological')
      expect(Conversations::RowFacts).to have_received(:call).once
      expect(Conversations::RowFacts).to have_received(:call).with(user: user, notifications: [row])

      get organisation_notifications_path(organisation, state_filters: %w[read unread], format: :json)
      expect(response).to have_http_status(:ok)
      expect(Conversations::RowFacts).to have_received(:call).once

      get organisation_notifications_path(organisation, state_filters: %w[read unread], view_mode: 'chronological')
      expect(Conversations::RowFacts).to have_received(:call).twice
    end

    it 'answers the row redraw with 404 while conversations are switched off' do
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      stream = { 'Accept' => 'text/vnd.turbo-stream.html' }
      get row_organisation_notification_path(organisation, row), headers: stream
      expect(response).to have_http_status(:ok)

      switch_conversations(on: false)
      get row_organisation_notification_path(organisation, row), headers: stream
      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include('turbo-stream')
    end

    it 'answers the row of somebody else, and a row the person no longer reads, like no row' do
      own, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      theirs, = conversation_notification_row(organisation: organisation, recipient: colleague, author: colleague, title: 'Fremd')
      stream = { 'Accept' => 'text/vnd.turbo-stream.html' }
      get row_organisation_notification_path(organisation, own), headers: stream
      expect(response).to have_http_status(:ok)

      get row_organisation_notification_path(organisation, theirs), headers: stream
      expect(response).to have_http_status(:not_found)

      ActsAsTenant.with_tenant(organisation) { ConversationParticipant.where(conversation: conversation, user: user).delete_all }
      get row_organisation_notification_path(organisation, own), headers: stream
      expect(response).to have_http_status(:not_found)
    end

    it 'answers the frame of the conversation with the id the lane holds and its name, like the registry walk' do
      _row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      get Inbox::ObjectFrame.path(conversation, organisation: organisation.id, project: nil), headers: { 'Turbo-Frame' => 'ticket_display_frame' }

      expect(response).to have_http_status(:ok)
      answer = Nokogiri::HTML(response.body)
      expect(answer.at_css('turbo-frame#ticket_display_frame [data-lane-title]').text).to include(conversation.title)
      expect(response.body).not_to include('<html')
    end
  end

  # Every entry of the registry that promises a display has the road for it: the object's own
  # controller answers its frame address with the frame the lane holds. The example walks the
  # registry, so an entry without that road is red.
  describe 'the registry against the controllers' do
    let(:objects) do
      { Note => note, Document => titled_document(organisation, project, 'Angebot', creator: colleague) }
    end

    it 'has an object of this spec for every entry with a display' do
      displays = Inbox::LaneKind::REGISTRY.select { |_klass, entry| entry.body == :frame }.keys

      expect(displays).not_to be_empty
      expect(displays - objects.keys).to eq([])
    end

    Inbox::LaneKind::REGISTRY.select { |_klass, entry| entry.body == :frame }.each_key do |klass|
      it "answers the frame of a #{klass.name} with the id the lane holds and the object's title" do
        object = objects.fetch(klass)
        address = Inbox::ObjectFrame.path(object, organisation: organisation.id, project: project.id)

        get address, headers: { 'Turbo-Frame' => 'ticket_display_frame' }

        expect(response).to have_http_status(:ok)
        answer = Nokogiri::HTML(response.body)
        expect(answer.at_css('turbo-frame#ticket_display_frame')).to be_present
        expect(answer.at_css('turbo-frame#ticket_display_frame [data-lane-title]').text).to include(object.title)
        expect(response.body).not_to include('<html')
      end
    end
  end

  # Probe A15 (S4a): the activity page of a project shows the object of an event in the same
  # frame, and it asks the same builder for the address. A second list of classes there would
  # drift from the one the inbox reads.
  describe 'the one builder of the frame address' do
    it 'is what the activity page of a project loads its lane from' do
      activity = project_event(organisation, project, 'note_created', actor: colleague, secondary: note,
                                                                      parameters: { 'note_title' => note.title })
      allow(Inbox::ObjectFrame).to receive(:path).and_call_original
      allow(Inbox::ObjectFrame).to receive(:path).with(note, organisation: organisation, project: project)
                                                 .and_return('/the-one-builder-answered')

      get organisation_project_activities_path(organisation, project, activity_id: activity.id)

      expect(response).to have_http_status(:ok)
      frame = Nokogiri::HTML(response.body).at_css('turbo-frame#ticket_display_frame')
      expect(frame['src']).to eq('/the-one-builder-answered')
    end
  end

  describe '"what was new"' do
    def lines(doc)
      doc.css('.inbox-new-activity__item').map { |item| item.text.squish }
    end

    it 'lists every unread event of a project row and names the object of each' do
      meeting = ActsAsTenant.with_tenant(organisation) { create(:meeting, project: project, organisation: organisation, title: 'Kickoff') }
      event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }, created_at: 3.hours.ago)
      event_row('meeting_created', secondary: meeting, parameters: { 'meeting_title' => 'Kickoff' }, created_at: 2.hours.ago)
      newest = note_row(created_at: 1.hour.ago)

      found = lines(lane(newest))

      card = 'views.organisations.notifications.pane.event_card'
      expect(found.size).to eq(3)
      expect(found[0]).to include('Kai Kollege', I18n.t("#{card}.note_created.what"), 'Protokoll Kickoff')
      expect(found[1]).to include('Kai Kollege', I18n.t("#{card}.meeting_created.what"), 'Kickoff')
      expect(found[2]).to include('Kai Kollege', I18n.t("#{card}.member_added.what"), 'Mia Neu')
      # Plain lines, no links.
      expect(lane(newest).css('.inbox-new-activity a')).to be_empty
    end

    # Probe A06 (S4a): the block reads the row's own subject, not every subject of its type.
    it 'lists the events of this project only, not those of another project' do
      other_project = ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Lager') }
      project_event_row(organisation, other_project, 'note_created', recipient: user, actor: colleague,
                                                                     parameters: { 'note_title' => 'Inventur Lager' }, activity: false)
      mine = note_row

      found = lines(lane(mine))

      expect(found.size).to eq(1)
      expect(found.first).to include('Protokoll Kickoff')
      expect(response.body).not_to include('Inventur Lager')
    end

    it 'lists the notifications of this ticket only, not those of another ticket' do
      ticket_row = lambda do |title|
        ActsAsTenant.with_tenant(organisation) do
          ticket = create(:ticket, project: project, organisation: organisation, title: title)
          create(:notification, recipient: user, actor: colleague, organisation: organisation, project: project,
                                notifiable: ticket, event_type: 'ticket_commented', channel: 'in_app', state: :delivered)
        end
      end
      ticket_row.call('Zahlung pruefen')
      mine = ticket_row.call('Login bricht ab')

      doc = lane(mine)

      expect(doc.at_css('turbo-frame#ticket_pane').text).to include('Login bricht ab')
      expect(lines(doc).size).to eq(1)
    end

    it 'leaves out a read event' do
      event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }, state: :read, read_at: 1.hour.ago)
      newest = note_row

      expect(lines(lane(newest)).size).to eq(1)
    end

    context 'for a person who may not read the tickets area' do
      let(:role) { create(:role, organisation: organisation) }

      before do
        ActsAsTenant.with_tenant(organisation) do
          create(:project_permission, user: user, project: project, notes_access: 'read_only', tickets_access: 'no_access')
        end
      end

      it 'names the note and leaves the moved ticket out, in the block and in the list' do
        moved = event_row('ticket_moved_in', parameters: { 'ticket_title' => 'GEHEIMES TICKET', 'ticket_number' => 7 },
                                             created_at: 30.minutes.ago)
        newest = note_row(created_at: 1.hour.ago)

        doc = lane(newest)

        expect(lines(doc).size).to eq(1)
        expect(lines(doc).first).to include('Protokoll Kickoff')
        expect(response.body).not_to include('GEHEIMES TICKET')

        get organisation_notifications_path(organisation, state_filters: %w[read unread])
        list = Nokogiri::HTML(response.body)
        expect(list.css('.inbox-row').map { |row| row['data-notification-id'] }).to eq([newest.id])
        expect(response.body).not_to include('GEHEIMES TICKET', moved.id)
      end
    end

    it 'lists the notifications of a ticket for a ticket row, and no event of its project' do
      ticket = ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, organisation: organisation, title: 'Login bricht ab') }
      ticket_row = ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: user, actor: colleague, organisation: organisation, project: project,
                              notifiable: ticket, event_type: 'ticket_commented', channel: 'in_app', state: :delivered)
      end
      note_row

      found = lines(lane(ticket_row))

      expect(found.size).to eq(1)
      expect(found.first).to include('Kai Kollege', I18n.t('views.organisations.notifications.event_short.ticket_commented'))
      expect(found.first).not_to include('Protokoll Kickoff')
    end
  end

  # An action on the open row swaps the head's buttons and nothing else of the lane: the
  # frame of a note would load again, and a draft in it would be lost.
  describe 'an action on the open row' do
    def stream_patch(path, open:)
      referer = "http://www.example.com#{organisation_notifications_path(organisation, state_filters: %w[read unread], notification: open.id)}"
      patch path, headers: { 'Accept' => 'text/vnd.turbo-stream.html', 'Referer' => referer }
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    def pills_of(doc)
      stream = doc.at_css("turbo-stream[action='replace'][target='inbox_pane_status_pills']")
      stream && Nokogiri::HTML.fragment(stream.at_css('template').inner_html)
    end

    it 'swaps the head of an open note row to its new state and does not replace the lane' do
      row = note_row

      doc = stream_patch(mark_read_organisation_notification_path(organisation, row), open: row)

      pills = pills_of(doc)
      expect(pills.css('button').map { |button| button.text.squish }).to eq([words(:mark_unread), words(:archive)])
      expect(pills.at_css('a.inbox-lane-actions__open')['href']).to eq(note_page)
      expect(doc.css("turbo-stream[target='ticket_pane'], turbo-stream[target='ticket_display_frame']")).to be_empty
      expect(row.reload).to be_state_read
    end

    it 'swaps the head of an open card row and does not replace the lane' do
      row = event_row('member_added', parameters: { 'user_name' => 'Mia Neu' })

      doc = stream_patch(archive_organisation_notification_path(organisation, row), open: row)

      pills = pills_of(doc)
      expect(pills.css('button').map { |button| button.text.squish }).to eq([words(:unarchive)])
      expect(pills.at_css('a')).to be_nil
      expect(doc.css("turbo-stream[target='ticket_pane']")).to be_empty
    end

    # Review round 5 (finding 8): the head of an open conversation, drawn again after an action
    # on its row, keeps its way to the conversation (lane_kind_for_head resolves the kind
    # through the read rule), as it does above the organisations.
    it 'swaps the head of an open conversation row with its way to the conversation', :conversations_on do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      doc = stream_patch(mark_read_organisation_notification_path(organisation, row), open: row)

      pills = pills_of(doc)
      expect(pills.css('button').map { |button| button.text.squish }).to eq([words(:mark_unread), words(:archive)])
      expect(pills.at_css('a.inbox-lane-actions__open')['href']).to eq(organisation_conversation_path(organisation, conversation))
      expect(doc.css("turbo-stream[target='ticket_pane'], turbo-stream[target='ticket_display_frame']")).to be_empty
    end

    it 'leaves the head alone when the acted row is not the open one' do
      open_row = note_row
      other = event_row('member_added', parameters: { 'user_name' => 'Mia Neu' })
      other.update!(notifiable: ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Lager') })

      doc = stream_patch(mark_read_organisation_notification_path(organisation, other), open: open_row)

      expect(doc.at_css("turbo-stream[target='inbox_master_list']")).to be_present
      expect(pills_of(doc)).to be_nil
    end
  end

  # The switch of one organisation (organisations.conversations_enabled), with
  # LALABASE_CONVERSATIONS unset: Lea is a member of Nord, switched on, and of Süd. A row of
  # Süd written while Süd was on is drawn and opened, once Süd is switched off, exactly as
  # every row about a conversation was before the switch existed; Nord's open as before.
  describe 'a row about a conversation, the switch of one organisation' do
    let(:sued) { create(:organisation, name: 'Süd GmbH') }
    let(:stream) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

    before do
      switch_conversations(on: false)
      organisation.update!(conversations_enabled: true)
      ActsAsTenant.with_tenant(sued) do
        create(:membership, user: user, organisation: sued, role: create(:admin_role, organisation: sued), active: true)
      end
    end

    def missing?(answer)
      answer.at_css('turbo-frame#ticket_pane .inbox-lane-notice__title')&.text ==
        I18n.t('views.organisations.notifications.pane.missing_title')
    end

    def frame_path(org, conversation)
      organisation_conversation_path(org, conversation, frame: 'content', frame_id: 'ticket_display_frame')
    end

    def sued_lane(**query)
      get organisation_notifications_path(sued, state_filters: %w[read unread], **query), headers: frame
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    it 'opens a row of the organisation that is on, and draws a row of the one switched off by its event' do
      nord_row, nord_conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      sued.update!(conversations_enabled: true)
      sued_row, sued_conversation = conversation_notification_row(organisation: sued, recipient: user, author: colleague,
                                                                  title: 'Lager Süd')
      expect(sued_lane(notification: sued_row.id).at_css('turbo-frame#ticket_display_frame')['src'])
        .to eq(frame_path(sued, sued_conversation))
      sued.update!(conversations_enabled: false)

      expect(lane(nord_row).at_css('turbo-frame#ticket_display_frame')['src']).to eq(frame_path(organisation, nord_conversation))

      pane = sued_lane(notification: sued_row.id).at_css('turbo-frame#ticket_pane')
      expect(controller.instance_variable_get(:@pane_state)).to eq(:non_ticket)
      expect(pane.at_css('a.inbox-lane-notice__link')['href']).to start_with(open_organisation_notification_path(sued, sued_row))
      expect_no_trace_of_conversation(pane.to_html, sued_conversation)

      get organisation_notifications_path(sued, state_filters: %w[read unread])
      label = I18n.t('views.organisations.notifications.event_short.conversation_posted')
      title = Nokogiri::HTML(response.body).at_css("[data-notification-id='#{sued_row.id}'] .inbox-row__title")
      expect(title.text.strip).to eq(label)
      expect_no_trace_of_conversation(response.body, sued_conversation)
    end

    it 'answers the row redraw of the organisation switched off with 404, and leads its row to its own target' do
      nord_row, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      sued_row, sued_conversation = conversation_notification_row(organisation: sued, recipient: user, author: colleague,
                                                                  title: 'Lager Süd')
      expect(ActsAsTenant.with_tenant(sued) { Notification.exists?(sued_row.id) }).to be(true)

      get row_organisation_notification_path(organisation, nord_row), headers: stream
      expect(response).to have_http_status(:ok)
      get row_organisation_notification_path(sued, sued_row), headers: stream
      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include('turbo-stream')

      get open_organisation_notification_path(organisation, nord_row)
      expect(response.location).to include(organisation_conversation_path(organisation, nord_row.notifiable_id))
      get open_organisation_notification_path(sued, sued_row)
      expect(response).to have_http_status(:redirect)
      expect(response.location).not_to include('/conversations')
      expect(response.location).not_to include(sued_conversation.id)
    end

    it 'opens no lane for ?conversation= and ?new=conversation in the organisation switched off' do
      _row, nord_conversation = conversation_notification_row(organisation: organisation, recipient: colleague, author: user)
      _row, sued_conversation = conversation_notification_row(organisation: sued, recipient: colleague, author: user,
                                                              title: 'Lager Süd')

      get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: nord_conversation.id),
          headers: frame
      expect(Nokogiri::HTML(response.body).at_css('turbo-frame#ticket_display_frame')['src'])
        .to eq(frame_path(organisation, nord_conversation))
      get organisation_notifications_path(organisation, state_filters: %w[read unread], new: 'conversation'), headers: frame
      expect(Nokogiri::HTML(response.body).at_css('form#new_conversation_form')).to be_present

      expect(missing?(sued_lane(conversation: sued_conversation.id))).to be(true)
      expect(response.body).not_to include(sued_conversation.id)
      expect(missing?(sued_lane(new: 'conversation'))).to be(true)
      expect(response.body).not_to include('new_conversation_form')
    end

    it 'names each conversation row of the organisation that is on with as many statements for ten rows as for two' do
      list = lambda do
        capture_sql { get organisation_notifications_path(organisation, state_filters: %w[read unread], view_mode: 'chronological') }.size
      end
      rows = Array.new(2) { |n| conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: "Gespraech #{n}").first }
      list.call # warm-up
      with_two = list.call
      expect(Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech 0', 'Gespraech 1')

      rows += Array.new(8) { |n| conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: "Gespraech #{n + 2}").first }
      with_ten = list.call

      expect(Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech 9')
      expect(rows.size).to eq(10)
      expect(with_ten).to eq(with_two)
    end
  end

  # The kind icon of a row follows the person who looks, not the row's organisation: in the
  # list of an organisation that is off, a person with another organisation switched on sees
  # the icons as everywhere else; nobody else does. The variable is unset.
  describe 'the kind icon, the switch of one organisation' do
    let(:sued) { create(:organisation, name: 'Süd GmbH') }

    before do
      switch_conversations(on: false)
      ActsAsTenant.with_tenant(sued) do
        create(:membership, user: user, organisation: sued, role: create(:admin_role, organisation: sued), active: true)
      end
    end

    it 'is drawn on the row the lane draws again, for a person with an organisation that is on' do
      organisation.update!(conversations_enabled: true)
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      redrawn = lane(row).at_css(%(turbo-stream[action="replace"][target="notification_#{row.id}"] template))

      expect(redrawn.at_css('.inbox-row__title')).to be_present
      expect(redrawn.at_css('.inbox-row__kind')).to be_present
    end

    it 'is drawn in the list of an organisation that is off for a person with another organisation on, and not otherwise' do
      sued_row, = conversation_notification_row(organisation: sued, recipient: user, author: colleague, title: 'Lager Süd')
      icon = "[data-notification-id='#{sued_row.id}'] .inbox-row__kind"
      organisation.update!(conversations_enabled: true)

      get organisation_notifications_path(sued, state_filters: %w[read unread])
      expect(Nokogiri::HTML(response.body).at_css(icon)).to be_present

      organisation.update!(conversations_enabled: false)
      get organisation_notifications_path(sued, state_filters: %w[read unread])
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css("[data-notification-id='#{sued_row.id}']")).to be_present
      expect(Nokogiri::HTML(response.body).at_css(icon)).to be_nil
    end
  end
end
