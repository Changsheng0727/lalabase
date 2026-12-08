# frozen_string_literal: true

require 'rails_helper'

# What:  the short line of a notification a client shows (Notifications::RowLine, `line`
#        on GET /api/v1/notifications and the MCP tool list_notifications, API 1.23):
#        its text per action of a ticket row in German and in English, its detail, and
#        whether the row is quiet.
# Why:   the sentence of the token inbox (`message`) fell back for nearly every row,
#        repeated the ticket's number and title, and told every watcher "assigned to
#        you"; a client could not tell a comment from an edited description.
# How:   rows with the payload the fanout writes (Notifications::FanoutService#build_payload:
#        activity_id, action, parameters); the names an assignment needs come in as
#        Notifications::Serializer.rows reads them per page.
RSpec.describe Notifications::RowLine, :ci_guard do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:ticket) { create(:ticket, project: project, organisation: organisation, title: 'Dachrinne reinigen') }
  let(:actor) { create(:user, first_name: 'Quirin', last_name: 'Beispiel') }
  let(:reader) { create(:user, first_name: 'Lea', last_name: 'Leser') }

  before { ActsAsTenant.current_tenant = organisation }

  after do
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  # The keywords besides the four named ones are the event's parameters.
  def row(action, parameters = {}, notifiable: ticket, event_type: 'system_message', payload: nil, **more)
    parameters = parameters.merge(more).stringify_keys
    payload ||= { 'activity_id' => SecureRandom.uuid, 'action' => action, 'parameters' => parameters }
    build(:notification, recipient: reader, organisation: organisation, project: project, notifiable: notifiable,
                         actor: actor, event_type: event_type, channel: 'in_app', payload: payload)
  end

  def line(notification, locale: :de, viewer: reader, people: {})
    I18n.with_locale(locale) { described_class.new(notification, viewer: viewer, people: people).to_h }
  end

  def web_words(notification, locale: :de)
    I18n.with_locale(locale) { Inbox::ActivityLine.new(notification).who_did_what }
  end

  describe 'the text of a ticket row, one example per action of the table' do
    {
      'post_added' => ['Quirin Beispiel hat kommentiert', 'Quirin Beispiel commented', false],
      'status_changed' => ['Quirin Beispiel hat den Status geändert', 'Quirin Beispiel changed the status', false],
      'priority_changed' => ['Quirin Beispiel hat die Priorität geändert', 'Quirin Beispiel changed the priority', false],
      'moved' => ['Quirin Beispiel hat das Ticket verschoben', 'Quirin Beispiel moved the ticket', false],
      'created' => ['Quirin Beispiel hat das Ticket angelegt', 'Quirin Beispiel created the ticket', false],
      'description_changed' => ['Quirin Beispiel hat die Beschreibung geändert', 'Quirin Beispiel changed the description', true],
      'title_changed' => ['Quirin Beispiel hat den Titel geändert', 'Quirin Beispiel changed the title', true],
      'custom_attributes_changed' => ['Quirin Beispiel hat Felder geändert', 'Quirin Beispiel changed fields', true],
      'updated' => ['Quirin Beispiel hat das Ticket geändert', 'Quirin Beispiel changed the ticket', true],
      'subscriber_added' => ['Quirin Beispiel hat die Beobachter geändert', 'Quirin Beispiel changed the watchers', true],
      'subscriber_removed' => ['Quirin Beispiel hat die Beobachter geändert', 'Quirin Beispiel changed the watchers', true]
    }.each do |action, (german, english, quiet)|
      it "words #{action} in both languages, without the ticket's number or title" do
        notification = row(action, display_name: ticket.display_title)

        expect(line(notification, locale: :de)).to eq(text: german, detail: nil, quiet: quiet)
        expect(line(notification, locale: :en)).to eq(text: english, detail: nil, quiet: quiet)
        [german, english].each do |text|
          expect(text).not_to include(ticket.title)
          expect(text).not_to include("##{ticket.number}")
        end
      end
    end
  end

  describe 'an assignment, by who reads it' do
    let(:assignee) { create(:user, first_name: 'Berta', last_name: 'Beispiel') }
    let(:watcher) { create(:user, first_name: 'Wanda', last_name: 'Wache') }
    let(:people) do
      { notification.payload['activity_id'] => { id: assignee.id, name: assignee.display_name, organisation_id: organisation.id } }
    end

    {
      'assigned' => {
        de: ['Quirin Beispiel hat dir das Ticket zugewiesen', 'Quirin Beispiel hat das Ticket Berta Beispiel zugewiesen',
             'Quirin Beispiel hat das Ticket zugewiesen'],
        en: ['Quirin Beispiel assigned the ticket to you', 'Quirin Beispiel assigned the ticket to Berta Beispiel',
             'Quirin Beispiel assigned the ticket']
      },
      'unassigned' => {
        de: ['Quirin Beispiel hat dir das Ticket abgenommen', 'Quirin Beispiel hat Berta Beispiel vom Ticket genommen',
             'Quirin Beispiel hat eine Zuweisung entfernt'],
        en: ['Quirin Beispiel took the ticket from you', 'Quirin Beispiel took Berta Beispiel off the ticket',
             'Quirin Beispiel removed an assignment']
      }
    }.each do |action, texts|
      context "when the row is #{action}" do
        let(:notification) { row(action, display_name: ticket.display_title, user_role: 'Member') }

        it 'says "you" to the person it names, in both languages' do
          expect(line(notification, locale: :de, viewer: assignee, people: people)[:text]).to eq(texts[:de][0])
          expect(line(notification, locale: :en, viewer: assignee, people: people)[:text]).to eq(texts[:en][0])
        end

        it 'names the person to a watcher, never "you"' do
          expect(line(notification, locale: :de, viewer: watcher, people: people)[:text]).to eq(texts[:de][1])
          expect(line(notification, locale: :en, viewer: watcher, people: people)[:text]).to eq(texts[:en][1])
        end

        it 'names nobody when the person is not known (deleted, or the activity is gone)' do
          expect(line(notification, locale: :de, viewer: watcher, people: {})[:text]).to eq(texts[:de][2])
          expect(line(notification, locale: :en, viewer: watcher, people: {})[:text]).to eq(texts[:en][2])
          expect(line(notification, locale: :de, viewer: assignee, people: {})[:text]).to eq(texts[:de][2])
        end

        it 'is neither quiet nor has a detail' do
          expect(line(notification, viewer: watcher, people: people)).to include(detail: nil, quiet: false)
        end
      end
    end

    it 'asks for the person of an assignment on a ticket row only' do
      assignment = row('assigned', display_name: ticket.display_title)
      comment = row('post_added', post_excerpt: 'Leiter steht im Schuppen')
      on_project = row('assigned', {}, notifiable: project)
      without_id = row('assigned', {}, payload: { 'action' => 'assigned', 'parameters' => {} })

      expect(described_class.assignment_activity_ids([assignment, comment, on_project, without_id]))
        .to eq([assignment.payload['activity_id']])
    end
  end

  describe 'the detail' do
    it 'quotes the excerpt of a public comment in the quotes of the language' do
      notification = row('post_added', display_name: ticket.display_title, post_excerpt: 'Die Leiter steht im Schuppen')

      expect(line(notification, locale: :de)[:detail]).to eq('„Die Leiter steht im Schuppen“')
      expect(line(notification, locale: :en)[:detail]).to eq('“Die Leiter steht im Schuppen”')
    end

    it 'has none for a private comment, which carries no excerpt' do
      notification = row('post_added', display_name: ticket.display_title, has_attachments: false)

      expect(line(notification)).to eq(text: 'Quirin Beispiel hat kommentiert', detail: nil, quiet: false)
    end

    it 'reads the excerpt at the top of an older payload too' do
      notification = row('post_added', {}, payload: { 'action' => 'post_added', 'post_excerpt' => 'Alte Form' })
      newer = row('post_added', { post_excerpt: 'Neue Form' })

      expect(line(notification)[:detail]).to eq('„Alte Form“')
      expect(line(newer)[:detail]).to eq('„Neue Form“')
    end

    it 'has none for a status or a priority: their parameters hold the stored option key, not its label' do
      status = row('status_changed', from_status: 'backlog', to_status: 'in_progress')
      priority = row('priority_changed', from_priority: 'low', to_priority: 'high')

      expect([line(status)[:detail], line(priority)[:detail]]).to eq([nil, nil])
    end

    it 'has none for a moved ticket, whose project names may be out of reach' do
      notification = row('moved', from_project_name: 'Geheimprojekt', to_project_name: 'Offenes Projekt')

      expect(line(notification)).to eq(text: 'Quirin Beispiel hat das Ticket verschoben', detail: nil, quiet: false)
    end

    context 'when the comment turns private later (Posts::ExcerptRedaction)' do
      let(:author) { create(:user, first_name: 'Quirin', last_name: 'Beispiel') }

      before do
        Prosopite.pause do
          [author, reader].each do |user|
            create(:membership, user: user, organisation: organisation)
            create(:project_permission, user: user, project: project, tickets_access: :read_write)
          end
          NotificationSubscription.create!(user: reader, subscribable: ticket, mode: :follow)
        end
      end

      it 'loses the excerpt with the activity it was copied from' do
        post = Prosopite.pause do
          Actors::SavePost.call(ticket: ticket, params: { content: 'Der Schlüssel liegt unter der Matte' },
                                current_user: author).resource
        end
        activity = Activity.find_by!(action: 'post_added', secondary: post)
        outbox = create(:outbox_event, organisation: organisation, activity: activity,
                                       event_type: Notifications::Constants.derive_event_type(activity.key, activity.action),
                                       payload: activity.parameters)
        Prosopite.pause { Notifications::FanoutService.new(outbox).call }
        notification = Notification.find_by!(recipient: reader, notifiable: ticket)

        expect(line(notification)[:detail]).to eq('„Der Schlüssel liegt unter der Matte“')

        Posts::ExcerptRedaction.call(post: post)

        expect(line(notification.reload)[:detail]).to be_nil
      end
    end
  end

  describe 'quiet' do
    described_class::QUIET_ACTIONS.each do |action|
      it "is quiet for #{action} on a ticket" do
        expect(line(row(action))[:quiet]).to be(true)
      end
    end

    it 'is not quiet for the same action on a project' do
      notification = row('updated', {}, notifiable: project, event_type: 'project_announcement')

      expect(line(notification)).to eq(text: web_words(notification), detail: nil, quiet: false)
      expect(line(row('updated'))[:quiet]).to be(true)
    end

    it 'is not quiet for an action it does not know, which speaks as the web inbox does' do
      notification = row('tags_changed', {}, event_type: 'ticket_status_changed')

      expect(line(notification)).to eq(text: web_words(notification), detail: nil, quiet: false)
      expect(line(notification, locale: :en)[:text]).to eq(web_words(notification, locale: :en))
    end

    it 'is not quiet for a row without an action' do
      notification = row(nil, {}, payload: {})

      expect(line(notification)).to eq(text: web_words(notification), detail: nil, quiet: false)
    end

    it 'is not quiet for a mention' do
      notification = row('mentioned', {}, event_type: 'mention')

      expect(line(notification)).to eq(text: 'Quirin Beispiel hat dich erwähnt', detail: nil, quiet: false)
    end

    it 'is not quiet for a conversation, and names nothing of it' do
      conversation_row, conversation = conversation_notification_row(organisation: organisation, recipient: reader,
                                                                     author: actor)
      as_edit = conversation_row.dup.tap { |copy| copy.payload = conversation_row.payload.merge('action' => 'updated') }

      expect(line(conversation_row)).to eq(text: 'Quirin Beispiel hat dir geschrieben', detail: nil, quiet: false)
      expect(line(as_edit)).to eq(text: 'Quirin Beispiel hat dir geschrieben', detail: nil, quiet: false)
      expect(line(conversation_row)[:text]).not_to include(conversation.title)
    end
  end

  # The web inbox has no short words for five event types; its line would fall
  # back to the English name of the type ("Tickets bulk changed"), for a German
  # reader too.
  describe 'a row of an event type the web inbox has no short words for' do
    {
      'tickets_bulk_changed' => ['Quirin Beispiel hat mehrere Tickets geändert', 'Quirin Beispiel changed several tickets'],
      'tickets_bulk_moved' => ['Quirin Beispiel hat mehrere Tickets verschoben', 'Quirin Beispiel moved several tickets'],
      'tickets_bulk_deleted' => ['Quirin Beispiel hat mehrere Tickets gelöscht', 'Quirin Beispiel deleted several tickets']
    }.each do |event_type, (german, english)|
      it "says what happened for #{event_type}, in German and in English" do
        notification = row(event_type, { ticket_ids: [] }, notifiable: project, event_type: event_type)

        expect(line(notification, locale: :de)).to eq(text: german, detail: nil, quiet: false)
        expect(line(notification, locale: :en)).to eq(text: english, detail: nil, quiet: false)
      end
    end

    {
      'index_completed' => ['Der Code-Index ist bereit', 'The code index is ready'],
      'index_failed' => ['Der Code-Index ist fehlgeschlagen', 'The code index failed']
    }.each do |event_type, (german, english)|
      it "says what happened for #{event_type}, which has no one who acted" do
        notification = row(nil, {}, notifiable: project, event_type: event_type, payload: {}).tap { |n| n.actor = nil }

        expect(line(notification, locale: :de)).to eq(text: german, detail: nil, quiet: false)
        expect(line(notification, locale: :en)).to eq(text: english, detail: nil, quiet: false)
      end
    end

    # The words a row of the type speaks with: its own here, else those of the web inbox.
    def words_key(event_type)
      return "notifications.line.events.#{event_type}" if described_class::EVENT_WORDS.include?(event_type)

      "views.organisations.notifications.event_short.#{event_type}"
    end

    Notifications::Constants::VALID_EVENT_TYPES.each do |event_type|
      it "has words in German and in English for #{event_type}, never the name of the type" do
        notification = row('some_action', {}, notifiable: project, event_type: event_type)

        %i[de en].each do |locale|
          expect(I18n.exists?(words_key(event_type), locale)).to be(true), "#{words_key(event_type)} in #{locale}"
          expect(line(notification, locale: locale)[:text]).not_to match(/translation missing/i)
        end
        expect(line(notification, locale: :de)[:text]).not_to include(event_type.humanize)
      end
    end

    # A missing translation does not raise in test: the line would read "Translation missing: …".
    it 'catches a type worded here whose words are missing (counter-test)' do
      stub_const("#{described_class}::EVENT_WORDS", described_class::EVENT_WORDS + ['document_added'])
      notification = row('some_action', {}, notifiable: project, event_type: 'document_added')

      expect(I18n.exists?(words_key('document_added'), :de)).to be(false)
      expect(line(notification, locale: :de)[:text]).to match(/translation missing/i)
    end

    it 'leaves a type the web inbox has words for to those words (counter-test)' do
      notification = row('some_action', {}, notifiable: project, event_type: 'document_added')

      expect(line(notification, locale: :de)[:text]).to eq(web_words(notification))
      expect(line(notification, locale: :en)[:text]).to eq(web_words(notification, locale: :en))
    end
  end

  # Serializer.rows reads the people of a whole page at once, across the
  # organisations of its rows: a row names only an activity of its own organisation.
  describe 'the person an assignment named, by organisation' do
    let(:assignee) { create(:user, first_name: 'Berta', last_name: 'Beispiel') }
    let(:notification) { row('assigned') }

    def people_in(organisation_id)
      { notification.payload['activity_id'] => { id: assignee.id, name: assignee.display_name,
                                                 organisation_id: organisation_id } }
    end

    it 'names no one when the activity is of another organisation' do
      expect(line(notification, people: people_in(SecureRandom.uuid))[:text])
        .to eq('Quirin Beispiel hat das Ticket zugewiesen')
    end

    it "names the person when the activity is of the row's organisation (counter-test)" do
      expect(line(notification, people: people_in(organisation.id))[:text])
        .to eq('Quirin Beispiel hat das Ticket Berta Beispiel zugewiesen')
    end
  end

  describe 'a grouped row' do
    it 'speaks as its last event' do
      notification = row('post_added', post_excerpt: 'Der letzte Kommentar')
      notification.group_count = 4

      expect(line(notification)).to eq(text: 'Quirin Beispiel hat kommentiert', detail: '„Der letzte Kommentar“', quiet: false)
    end
  end

  describe '.quiet_condition, the same list as SQL' do
    let(:recipient) { reader }

    def stored(action, notifiable: ticket, payload: nil)
      payload ||= { 'action' => action, 'parameters' => {} }
      create(:notification, recipient: recipient, organisation: organisation, project: project, notifiable: notifiable,
                            actor: actor, event_type: 'system_message', channel: 'in_app', payload: payload)
    end

    it 'holds for exactly the rows a line calls quiet, and for no row without an action' do
      rows = (described_class::QUIET_ACTIONS + %w[post_added assigned tags_changed]).map { |action| stored(action) } +
             [stored('updated', notifiable: project), stored(nil, payload: {})]

      quiet_ids = Notification.where(id: rows.map(&:id)).where(described_class.quiet_condition).pluck(:id)
      loud_ids = Notification.where(id: rows.map(&:id)).where(described_class.quiet_condition.not).pluck(:id)

      expect(quiet_ids).to match_array(rows.select { |r| line(r)[:quiet] }.map(&:id))
      expect(quiet_ids.size).to eq(described_class::QUIET_ACTIONS.size)
      expect(loud_ids).to match_array(rows.reject { |r| line(r)[:quiet] }.map(&:id))
    end
  end

  describe '.bundle_quiet?' do
    it 'is quiet only when every unread row is, and follows the shown row without unread ones' do
      expect(described_class.bundle_quiet?(unread: 2, unread_loud: 1, shown: true)).to be(false)
      expect(described_class.bundle_quiet?(unread: 2, unread_loud: 0, shown: false)).to be(true)
      expect(described_class.bundle_quiet?(unread: 0, unread_loud: 0, shown: true)).to be(true)
      expect(described_class.bundle_quiet?(unread: 0, unread_loud: 0, shown: false)).to be(false)
    end
  end
end
