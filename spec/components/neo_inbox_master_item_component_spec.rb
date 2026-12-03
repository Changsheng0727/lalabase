# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NeoInboxMasterItemComponent, type: :component do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let(:ticket) { ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project) } }
  let(:notification) do
    ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: user, organisation: organisation,
                            project: project, notifiable: ticket, channel: 'in_app')
    end
  end

  before do
    ActsAsTenant.current_tenant = organisation
    # link_url calls helpers.current_organisation (controller method) — stub it
    # in the isolated component test.
    allow_any_instance_of(ApplicationController).to receive(:current_organisation).and_return(organisation)
  end

  it 'zeigt den Ticket-Titel vorn und darunter wer, was und wo' do
    render_inline(described_class.new(notification: notification))
    expect(page).to have_css('.inbox-row__title', text: ticket.title)
    expect(page).to have_css('.inbox-row__meta-text', text: project.name)
  end

  it 'zeigt "N neu" ab zwei ungelesenen Meldungen eines gebündelten Tickets' do
    render_inline(described_class.new(notification: notification, group_count: 5, group_unread: 3))
    expect(page).to have_css('.inbox-row__new', text: I18n.t('views.organisations.notifications.item.new_count', count: 3))
  end

  it 'zeigt KEIN "neu" bei einer einzigen ungelesenen Meldung (Punkt und fetter Titel genuegen)' do
    render_inline(described_class.new(notification: notification, group_count: 5, group_unread: 1))
    expect(page).not_to have_css('.inbox-row__new')
    expect(page).to have_css('.inbox-row--unread')
  end

  it 'markiert die Zeile als ungelesen, wenn group_unread > 0' do
    notification.update!(state: 'read', read_at: 1.hour.ago)
    render_inline(described_class.new(notification: notification, group_count: 2, group_unread: 1))
    # The app-wide unread dot (Neo::UnreadMarkerComponent), the same as in the ticket rows
    expect(page).to have_css('[data-unread-marker="dot"]')
  end

  it 'markiert die Zeile als gelesen, wenn group_unread == 0, und behaelt das Auswahlkaestchen' do
    render_inline(described_class.new(notification: notification, group_count: 2, group_unread: 0))
    expect(page).to have_css('.inbox-row:not(.inbox-row--unread)')
    expect(page).not_to have_css('[data-unread-marker]')
    expect(page).to have_css('input.inbox-row__check[data-inbox-bulk-select-target="checkbox"]')
    expect(page).to have_no_css('input.inbox-row__check[data-organisation-id], input.inbox-row__check[data-organisation-name]')
  end

  # The inbox above the organisations (AllInboxesController).
  context 'with the name of its organisation' do
    before do
      allow_any_instance_of(ApplicationController).to receive_messages(current_organisation: nil,
                                                                       page_above_organisations?: true)
      render_inline(described_class.new(notification: notification, organisation_name: 'Nordwind GmbH'))
    end

    it 'names the organisation first in the small line' do
      expect(page.find('.inbox-row__meta-text').text).to start_with('Nordwind GmbH · ')
    end

    # S3: a ticket row opens in the lane of /inbox, as inside an organisation; below lg the
    # click controller still opens the full view in the row's organisation.
    it 'opens in the lane of this page, the full view on a narrow screen' do
      link = page.find('a.inbox-row__link')
      expect(link[:href]).to start_with('/inbox?')
      expect(link[:href]).to include("notification=#{notification.id}")
      expect(link['data-turbo-frame']).to eq('ticket_pane')
      expect(link['data-controller']).to eq('inbox-master-item')
      expect(link.native.attributes.keys).not_to include('data-inbox-master-item-lane-value')
      expect(link['data-inbox-master-item-fullview-url-value']).to start_with("/org/#{organisation.id}/inbox/")
    end

    it 'names its organisation at the bulk checkbox, for the question of the bulk bar' do
      box = page.find('input.inbox-row__check[data-inbox-bulk-select-target="checkbox"]', visible: :all)
      expect(box['data-organisation-id']).to eq(organisation.id)
      expect(box['data-organisation-name']).to eq('Nordwind GmbH')
    end

    it 'has the row menu on the addresses of that inbox' do
      actions = page.all('.inbox-row__menu form', visible: :all).pluck(:action)
      expect(actions).to eq(["/inbox/#{notification.id}/mark_read", "/inbox/#{notification.id}/archive"])
    end
  end

  # S4: what a row opens is Inbox::LaneKind's answer, not "is it a ticket". A row about a
  # project reports one of its events and opens in the lane like a ticket row; a subject the
  # lane does not know keeps the plain visit.
  describe 'a row about an event on a project' do
    let(:colleague) { create(:user, first_name: 'Kai', last_name: 'Kollege') }

    def event_row(action, parameters: {}, **attributes)
      project_event_row(organisation, project, action, recipient: user, actor: colleague, parameters: parameters,
                                                       activity: false, **attributes)
    end

    let(:note_row) { event_row('note_created', parameters: { 'note_title' => 'Protokoll Kickoff' }) }

    it 'opens in the lane of the inbox, with the wiring of a ticket row' do
      render_inline(described_class.new(notification: note_row))

      link = page.find('a.inbox-row__link')
      expect(link[:href]).to start_with("/org/#{organisation.id}/inbox?")
      expect(link[:href]).to include("notification=#{note_row.id}")
      expect(link['data-turbo-frame']).to eq('ticket_pane')
      expect(link['data-controller']).to eq('inbox-master-item')
      expect(link['data-action']).to eq('click->inbox-master-item#handleClick')
      expect(link['data-inbox-master-item-fullview-url-value']).to start_with("/org/#{organisation.id}/inbox/#{note_row.id}/open")
    end

    it 'opens in the lane of the page above the organisations there' do
      allow_any_instance_of(ApplicationController).to receive_messages(current_organisation: nil,
                                                                       page_above_organisations?: true)
      render_inline(described_class.new(notification: note_row, organisation_name: 'Nordwind GmbH'))

      link = page.find('a.inbox-row__link')
      expect(link[:href]).to start_with('/inbox?')
      expect(link[:href]).to include("notification=#{note_row.id}")
      expect(link['data-turbo-frame']).to eq('ticket_pane')
      expect(link['data-controller']).to eq('inbox-master-item')
    end

    it 'opens a row about an event without a display in the lane too (its card)' do
      render_inline(described_class.new(notification: event_row('member_added', parameters: { 'user_name' => 'Mia Neu' })))

      expect(page.find('a.inbox-row__link')['data-turbo-frame']).to eq('ticket_pane')
    end

    it 'keeps the plain visit for a subject the lane has no kind for' do
      person = create(:person, organisation: organisation)
      row = create(:notification, recipient: user, organisation: organisation, notifiable: person, channel: 'in_app')
      render_inline(described_class.new(notification: row))

      link = page.find('a.inbox-row__link')
      expect(link[:href]).to start_with("/org/#{organisation.id}/inbox/#{row.id}/open")
      expect(link['data-turbo-frame']).to eq('_top')
      expect(link['data-controller']).to be_nil
    end

    it 'shows the title of the note on a row that stands for one event' do
      render_inline(described_class.new(notification: note_row))

      expect(page).to have_css('.inbox-row__title', text: 'Protokoll Kickoff', exact_text: true)
      expect(page).to have_css('.inbox-row__meta-text', text: project.name)
    end

    it 'shows the name of the project on a bundle of two events' do
      render_inline(described_class.new(notification: note_row, group_count: 2, group_unread: 2))

      expect(page).to have_css('.inbox-row__title', text: project.name, exact_text: true)
      expect(page).to have_no_css('.inbox-row__title', text: 'Protokoll Kickoff')
    end

    it 'shows the name of the project on a notification that groups several events itself' do
      note_row.update!(group_count: 2)
      render_inline(described_class.new(notification: note_row))

      expect(page).to have_css('.inbox-row__title', text: project.name, exact_text: true)
    end

    it 'shows the name of the project for an event whose object has no title (a new member)' do
      render_inline(described_class.new(notification: event_row('member_added', parameters: { 'user_name' => 'Mia Neu' })))

      expect(page).to have_css('.inbox-row__title', text: project.name, exact_text: true)
    end

    it 'never titles a ticket row from its payload' do
      notification.update!(payload: { 'action' => 'post_added', 'parameters' => { 'note_title' => 'Nicht der Titel' } })
      render_inline(described_class.new(notification: notification))

      expect(page).to have_css('.inbox-row__title', text: ticket.title, exact_text: true)
    end
  end

  # A row about a conversation is titled by its event, never by the
  # conversation's title (that is for the people in it), and it leaves for the
  # notification's own address, not for a conversation.
  it 'titles a row about a conversation by its event and links to no conversation' do
    author = create(:user, organisation: organisation, first_name: 'Nina', last_name: 'Beispiel')
    row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: author)

    expect(row).to be_persisted
    expect(row.notifiable).to eq(conversation)
    expect(conversation.title).to eq('Budget Nord GmbH')

    html = render_inline(described_class.new(notification: row)).to_html

    label = I18n.t('views.organisations.notifications.event_short.conversation_posted')
    expect(page).to have_css('.inbox-row__title', text: label, exact_text: true)
    expect(page).to have_css('.inbox-row__meta-text', text: "Nina Beispiel #{label}", exact_text: true)
    expect_no_trace_of_conversation(html, conversation)
  end

  # The project of a conversation is a label; the row names none
  # (Notification#label_project), also where the row itself carried one.
  it 'names no project on a row about a conversation labelled with one' do
    author = create(:user, organisation: organisation, first_name: 'Nina', last_name: 'Beispiel')
    row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: author)
    labelled = create(:project, organisation: organisation, name: 'Relaunch-Zebra')
    conversation.update!(project: labelled)
    row.update_columns(project_id: labelled.id)
    expect(row.reload.project.name).to eq('Relaunch-Zebra')

    html = render_inline(described_class.new(notification: row)).to_html

    label = I18n.t('views.organisations.notifications.event_short.conversation_posted')
    expect(page).to have_css('.inbox-row__meta-text', text: "Nina Beispiel #{label}", exact_text: true)
    expect(html).not_to include('Relaunch-Zebra')
  end

  # Switched on, every row carries a kind icon (Inbox::RowKind), and a row about a
  # conversation names the conversation and its last message from the facts the list
  # read through the read rule (Conversations::RowFacts). Without a fact it is drawn as
  # before; and the markup names no id and no address of a conversation either way.
  describe 'switched on', :conversations_on do
    let(:author) { create(:user, organisation: organisation, first_name: 'Nina', last_name: 'Beispiel') }

    def row_about(notifiable_type_object, **attributes)
      ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: user, organisation: organisation, project: project,
                              notifiable: notifiable_type_object, channel: 'in_app', **attributes)
      end
    end

    def kind_icon_of(row, **options)
      render_inline(described_class.new(notification: row, **options))
      page.find('.inbox-row__kind', visible: :all)[:class].split.find { |name| name.start_with?('bi-') }
    end

    it 'draws the kind icon of every kind of row, flat and hidden from screen readers' do
      conversation_row, = conversation_notification_row(organisation: organisation, recipient: user, author: author)
      note = ActsAsTenant.with_tenant(organisation) { create(:note, project: project, creator: author, title: 'Protokoll') }
      document = ActsAsTenant.with_tenant(organisation) { create(:document, project: project, title: 'Angebot') }

      expect(kind_icon_of(conversation_row)).to eq('bi-chat')
      expect(page).to have_css('i.bi.inbox-row__kind[aria-hidden="true"]', visible: :all)
      expect(kind_icon_of(notification)).to eq('bi-hash')
      expect(kind_icon_of(row_about(note))).to eq('bi-journal-text')
      expect(kind_icon_of(row_about(document))).to eq('bi-file-earmark-text')
      expect(kind_icon_of(row_about(project, payload: { 'action' => 'meeting_created', 'parameters' => { 'meeting_title' => 'Weekly' } }))).to eq('bi-camera-video')
      expect(kind_icon_of(row_about(project, payload: { 'action' => 'note_created', 'parameters' => { 'note_title' => 'Protokoll' } }))).to eq('bi-journal-text')
      expect(kind_icon_of(row_about(project, payload: { 'action' => 'ticket_created', 'parameters' => { 'ticket_title' => 'Login' } }))).to eq('bi-hash')
      expect(kind_icon_of(row_about(project, payload: { 'action' => 'document_created', 'parameters' => { 'document_title' => 'Angebot' } })))
        .to eq('bi-file-earmark-text')
      expect(kind_icon_of(row_about(project, payload: { 'action' => 'note_created', 'parameters' => { 'note_title' => 'Protokoll' } }), group_count: 3)).to eq('bi-folder')
      expect(kind_icon_of(row_about(project, payload: { 'action' => 'member_added', 'parameters' => {} }))).to eq('bi-folder')
      group = ActsAsTenant.with_tenant(organisation) { create(:time_session_group, organisation: organisation) }
      expect(kind_icon_of(row_about(group))).to eq('bi-clock')
      expect(kind_icon_of(row_about(author))).to eq('bi-bell')
    end

    # The list hands in whether the person who looks has conversations anywhere
    # (InboxHelper#inbox_conversations_for_viewer?): every row of one list then has the same
    # look, whatever organisation it belongs to.
    it 'draws the kind icon as the list says for the person who looks, also with the variable unset' do
      switch_conversations(on: false)
      render_inline(described_class.new(notification: notification, kind_icons: true))
      expect(page).to have_css('i.bi.inbox-row__kind[aria-hidden="true"]', visible: :all)

      render_inline(described_class.new(notification: notification, kind_icons: false))
      expect(page).not_to have_css('.inbox-row__kind', visible: :all)
    end

    it 'draws no kind icon while conversations are switched off' do
      render_inline(described_class.new(notification: notification))
      expect(page).to have_css('.inbox-row__kind', visible: :all)

      switch_conversations(on: false)
      render_inline(described_class.new(notification: notification))
      expect(page).not_to have_css('.inbox-row__kind', visible: :all)
    end

    it 'names the conversation, its last message and the new ones from the fact, and no address of it' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: author)
      ActsAsTenant.with_tenant(organisation) do
        create(:conversation_post, conversation: conversation, organisation: organisation, user: author, body: 'Der Termin steht.')
        row.update!(group_count: 2)
      end
      facts = Conversations::RowFacts.call(user: user, notifications: [row])
      expect(facts).to have_key(conversation.id)

      html = render_inline(described_class.new(notification: row, conversation_facts: facts)).to_html

      expect(page).to have_css('.inbox-row__title', text: 'Budget Nord GmbH', exact_text: true)
      expect(page).to have_css('.inbox-row__meta-text', text: 'Nina Beispiel: Der Termin steht.', exact_text: true)
      expect(page).to have_css('.inbox-row__new', text: I18n.t('views.organisations.notifications.item.new_count', count: 2))
      expect(page.find('.inbox-row__new')[:title]).to eq(I18n.t('views.organisations.notifications.item.conversation_badge_title', count: 2))
      expect(html).not_to include(conversation.id)
      expect(html).not_to include('/conversations')
    end

    it 'says "Du" for the own last message and names the organisation first above the organisations' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: author, title: nil)
      ActsAsTenant.with_tenant(organisation) do
        create(:conversation_post, conversation: conversation, organisation: organisation, user: user, body: 'Passt so.')
      end
      facts = Conversations::RowFacts.call(user: user, notifications: [row])

      render_inline(described_class.new(notification: row, conversation_facts: facts, organisation_name: 'Nordwind GmbH'))

      you = I18n.t('views.organisations.conversations.shared.you')
      expect(page).to have_css('.inbox-row__title', text: 'Nina Beispiel', exact_text: true)
      expect(page).to have_css('.inbox-row__meta-text', text: "Nordwind GmbH · #{you}: Passt so.", exact_text: true)
    end

    # Review of PR 308 (finding 7): an erased account is hidden from its posts' author (User's
    # soft-delete scope); the conversation's own page names such an author as unknown, and so
    # does the row, instead of ": Termin steht".
    it 'names the author of the last message as unknown once that account was erased' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: author)
      ActsAsTenant.with_tenant(organisation) do
        create(:conversation_post, conversation: conversation, organisation: organisation, user: author, body: 'Termin steht')
      end
      author.soft_delete!
      facts = Conversations::RowFacts.call(user: user, notifications: [row])

      render_inline(described_class.new(notification: row, conversation_facts: facts, organisation_name: 'Nordwind GmbH'))

      unknown = I18n.t('views.helpers.application.unknown_user')
      expect(page).to have_css('.inbox-row__meta-text', text: "Nordwind GmbH · #{unknown}: Termin steht", exact_text: true)
    end

    # Review of PR 308 (finding 8): "3 neu" on a conversation counts its new messages, and its
    # title says that, not "1 Aktualisierung zu diesem Ticket" from the bundle of the list.
    it 'titles "n neu" of a conversation with its new messages' do
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: author)
      ActsAsTenant.with_tenant(organisation) { row.update!(group_count: 3) }
      facts = Conversations::RowFacts.call(user: user, notifications: [row])

      render_inline(described_class.new(notification: row, conversation_facts: facts, group_count: 1))

      title = I18n.t('views.organisations.notifications.item.conversation_badge_title', count: 3)
      expect(page).to have_css('.inbox-row__new', text: I18n.t('views.organisations.notifications.item.new_count', count: 3))
      expect(page.find('.inbox-row__new')[:title]).to eq(title)
    end

    # Review round 5 (finding 5a): a read keeps the count of the folded row (RowEvents.read_up_to!
    # leaves group_count), so a conversation row that is wholly read must not show "3 neu".
    it 'shows no "n neu" on a conversation row that is read' do
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: author)
      ActsAsTenant.with_tenant(organisation) { row.update!(group_count: 3, state: :read, read_at: Time.current) }
      facts = Conversations::RowFacts.call(user: user, notifications: [row])

      # As the list draws it: the row alone, none of it unread.
      render_inline(described_class.new(notification: row, conversation_facts: facts, group_count: 1, group_unread: 0))

      expect(page).to have_css('.inbox-row__title', text: 'Budget Nord GmbH')
      expect(page).not_to have_css('.inbox-row__new', visible: :all)
    end

    # Review of PR 308 (finding 14): the names in the row are spelled as the reader chose, as the
    # lane and the conversation's page spell them (viewer_display_name).
    it 'spells the people of the row as the reader chose' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: author, title: nil)
      ActsAsTenant.with_tenant(organisation) do
        create(:conversation_post, conversation: conversation, organisation: organisation, user: author, body: 'Hallo')
      end
      user.preference_store.set!('name_display', 'first_last_initial')
      allow_any_instance_of(ApplicationController).to receive(:current_user).and_return(user)
      facts = Conversations::RowFacts.call(user: user, notifications: [row])

      render_inline(described_class.new(notification: row, conversation_facts: facts))

      expect(page).to have_css('.inbox-row__title', text: 'Nina B.', exact_text: true)
      expect(page).to have_css('.inbox-row__meta-text', text: 'Nina B.: Hallo', exact_text: true)
    end

    it 'draws a conversation row without a fact by its event, as before' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: author)
      expect(Conversations::RowFacts.call(user: user, notifications: [row])).to have_key(conversation.id)

      html = render_inline(described_class.new(notification: row, conversation_facts: {})).to_html

      label = I18n.t('views.organisations.notifications.event_short.conversation_posted')
      expect(page).to have_css('.inbox-row__title', text: label, exact_text: true)
      expect_no_trace_of_conversation(html, conversation)
    end
  end
end
