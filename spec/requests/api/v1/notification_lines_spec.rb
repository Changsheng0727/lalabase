# frozen_string_literal: true

require 'rails_helper'

# What:  `line` on GET /api/v1/notifications (API 1.23.0, capability
#        notifications.lines) for an assignment, `bundle.quiet` on a list with
#        bundle=subject, and a page read without a query per row.
# Why:   who an assignment named stands in the activity, not in the payload, and
#        an assignment reaches the ticket's watchers too: only the person named
#        reads "dir", the others read the name, and a deleted person is named to
#        no one. A client draws a bundle quieter only when every unread row in it
#        is quiet, so an assignment never goes quiet under a later edit. The
#        names are read once per page (Notifications::Serializer.rows), never per
#        row.
# How:   the ticket tracks the assignment itself and the real fanout writes the
#        rows of the person named and of a watcher; each reader lists them with a
#        token of their own. The bundles are rows written with the payload the
#        fanout writes. Prosopite watches every example, so each example sends
#        one request.
RSpec.describe 'API V1 notification lines', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:project) { in_org { create(:project, organisation: organisation) } }
  let(:actor) { create(:user, first_name: 'Quirin', last_name: 'Beispiel') }
  let(:assignee) { create(:user, first_name: 'Berta', last_name: 'Beispiel') }
  let(:watcher) { create(:user, first_name: 'Lea', last_name: 'Leser') }

  after do
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def ticket_titled(title)
    in_org { create(:ticket, project: project, organisation: organisation, creator: actor, title: title) }
  end

  def token_of(user, organisations = [organisation])
    build(:personal_access_token, user: user, organisations: organisations).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  # The rows the reader's token lists.
  def list(reader, organisations = [organisation], **query)
    pat = Prosopite.pause { token_of(reader, organisations) }
    get '/api/v1/notifications', params: { status: 'all' }.merge(query), headers: { 'Authorization' => "Bearer #{pat.token}" }
    expect(response).to have_http_status(:ok)
    response.parsed_body['data']
  end

  def line(text, detail: nil, quiet: false) = { 'text' => text, 'detail' => detail, 'quiet' => quiet }

  def members!(*users, following: [])
    Prosopite.pause do
      users.each { |user| make_token_owner_a_member(user, organisation, projects: [project]) }
      in_org { following.each { |ticket| NotificationSubscription.create!(user: watcher, subscribable: ticket, mode: :follow) } }
    end
  end

  # The ticket tracks the event as the actor did it; the real fanout writes the rows.
  def track!(ticket, action, person)
    Prosopite.pause do
      in_org do
        Current.user = actor
        action == 'assigned' ? ticket.track_assignee_added(person) : ticket.track_assignee_removed(person)
        activity = Activity.where(trackable: ticket, action: action).order(:created_at).last
        outbox = create(:outbox_event, organisation: organisation, activity: activity,
                                       event_type: Notifications::Constants.derive_event_type(activity.key, activity.action),
                                       payload: activity.parameters)
        Notifications::FanoutService.new(outbox).call
        activity
      end
    end
  end

  describe 'an assignment, read by three readers' do
    let(:ticket) { ticket_titled('Dachrinne reinigen') }

    before { members!(actor, assignee, watcher, following: [ticket]) }

    {
      'assigned' => { you: 'Quirin Beispiel hat dir das Ticket zugewiesen',
                      named: 'Quirin Beispiel hat das Ticket Berta Beispiel zugewiesen',
                      named_en: 'Quirin Beispiel assigned the ticket to Berta Beispiel',
                      unnamed: 'Quirin Beispiel hat das Ticket zugewiesen' },
      'unassigned' => { you: 'Quirin Beispiel hat dir das Ticket abgenommen',
                        named: 'Quirin Beispiel hat Berta Beispiel vom Ticket genommen',
                        named_en: 'Quirin Beispiel took Berta Beispiel off the ticket',
                        unnamed: 'Quirin Beispiel hat eine Zuweisung entfernt' }
    }.each do |action, texts|
      context "when the ticket was #{action}" do
        let!(:activity) { track!(ticket, action, assignee) }

        it 'says "dir" to the person it named' do
          expect(list(assignee).pluck('line')).to eq([line(texts[:you])])
        end

        it 'names the person to a watcher, never "dir"' do
          expect(list(watcher).pluck('line')).to eq([line(texts[:named])])
        end

        it "names the person in the watcher's language" do
          Prosopite.pause { watcher.update!(language_preference: 'en') }

          expect(list(watcher).pluck('line')).to eq([line(texts[:named_en])])
        end

        it 'names no one after the person was deleted' do
          Prosopite.pause { assignee.soft_delete_and_anonymize! }

          expect(list(watcher).pluck('line')).to eq([line(texts[:unnamed])])
        end

        it 'names no one when the person is gone' do
          Prosopite.pause { in_org { activity.update!(secondary_id: SecureRandom.uuid) } }

          expect(list(watcher).pluck('line')).to eq([line(texts[:unnamed])])
        end
      end
    end
  end

  describe 'a page of several assignments' do
    let(:tickets) { ['Dachrinne reinigen', 'Zaun streichen', 'Tor richten'].map { |title| ticket_titled(title) } }
    let(:people) do
      [%w[Berta Beispiel], %w[Otto Muster], %w[Ida Probe]].map { |first, last| create(:user, first_name: first, last_name: last) }
    end

    before do
      members!(actor, watcher, *people, following: tickets)
      tickets.zip(people).each { |ticket, person| track!(ticket, 'assigned', person) }
      track!(tickets.first, 'unassigned', people.first)
    end

    it 'names every person, read once per page and not per row' do
      texts = list(watcher).map { |row| [row.dig('ticket', 'title'), row.dig('line', 'text')] }

      expect(texts).to contain_exactly(
        ['Dachrinne reinigen', 'Quirin Beispiel hat das Ticket Berta Beispiel zugewiesen'],
        ['Dachrinne reinigen', 'Quirin Beispiel hat Berta Beispiel vom Ticket genommen'],
        ['Zaun streichen', 'Quirin Beispiel hat das Ticket Otto Muster zugewiesen'],
        ['Tor richten', 'Quirin Beispiel hat das Ticket Ida Probe zugewiesen']
      )
    end

    it 'is caught by the guard when the person is read per row instead (counter-test)' do
      allow(Notifications::RowLine).to receive(:new).and_wrap_original do |original, notification, **options|
        ActsAsTenant.without_tenant { Activity.where(id: notification.payload['activity_id']).pick(:secondary_id) }
        original.call(notification, **options)
      end

      list(watcher)

      expect { Prosopite.finish }.to raise_error(Prosopite::NPlusOneQueriesError)
    end
  end

  # The ids the page reads come from the rows' payloads. A payload that named an
  # activity of another organisation must not bring its person along.
  describe 'the activity a row names' do
    let(:ticket) { ticket_titled('Dachrinne reinigen') }
    let(:stranger) { create(:user, first_name: 'Fritz', last_name: 'Fremd') }
    let(:elsewhere) { create(:organisation) }

    before { members!(actor, watcher) }

    # The watcher's row about the ticket, naming `activity` as the fanout would.
    def row_naming(activity)
      Prosopite.pause do
        in_org do
          create(:notification, recipient: watcher, organisation: organisation, notifiable: ticket, project: project,
                                actor: actor, event_type: 'ticket_assigned',
                                payload: { 'activity_id' => activity.id, 'action' => 'assigned', 'parameters' => {} })
        end
      end
    end

    def assignment_in(place, of_ticket)
      Prosopite.pause do
        ActsAsTenant.with_tenant(place) do
          Current.user = actor
          of_ticket.track_assignee_added(stranger)
          Activity.where(trackable: of_ticket, action: 'assigned').order(:created_at).last
        end
      end
    end

    it 'names no one when that activity is of another organisation' do
      other_ticket = Prosopite.pause do
        ActsAsTenant.with_tenant(elsewhere) do
          other_project = create(:project, organisation: elsewhere)
          create(:ticket, project: other_project, organisation: elsewhere, creator: actor, title: 'Fremdes Ticket')
        end
      end
      row_naming(assignment_in(elsewhere, other_ticket))

      expect(list(watcher).pluck('line')).to eq([line('Quirin Beispiel hat das Ticket zugewiesen')])
    end

    it "names the person when that activity is of the row's organisation (counter-test)" do
      row_naming(assignment_in(organisation, ticket))

      expect(list(watcher).pluck('line')).to eq([line('Quirin Beispiel hat das Ticket Fritz Fremd zugewiesen')])
    end

    # One page, two organisations of the reader: the page reads the activities of
    # both, and each row names only one of its own organisation. The row of the
    # other organisation that names the same activity is the counter-test.
    it 'names no one when that activity is of another organisation of the reader, whose row is on the page' do
      other_project, other_ticket = Prosopite.pause do
        ActsAsTenant.with_tenant(elsewhere) do
          place = create(:project, organisation: elsewhere)
          [place, create(:ticket, project: place, organisation: elsewhere, creator: actor, title: 'Fremdes Ticket')]
        end
      end
      Prosopite.pause { make_token_owner_a_member(watcher, elsewhere, projects: [other_project]) }
      activity = assignment_in(elsewhere, other_ticket)
      row_naming(activity)
      Prosopite.pause do
        ActsAsTenant.with_tenant(elsewhere) do
          create(:notification, recipient: watcher, organisation: elsewhere, notifiable: other_ticket, project: other_project,
                                actor: actor, event_type: 'ticket_assigned',
                                payload: { 'activity_id' => activity.id, 'action' => 'assigned', 'parameters' => {} })
        end
      end

      texts = list(watcher, [organisation, elsewhere]).map { |row| [row.dig('ticket', 'title'), row.dig('line', 'text')] }

      expect(texts).to contain_exactly(['Dachrinne reinigen', 'Quirin Beispiel hat das Ticket zugewiesen'],
                                       ['Fremdes Ticket', 'Quirin Beispiel hat das Ticket Fritz Fremd zugewiesen'])
    end
  end

  describe 'bundle.quiet' do
    let(:reader) { watcher }
    let(:fence) { ticket_titled('Zaun streichen') }
    let(:gate) { ticket_titled('Tor richten') }
    let(:roof) { ticket_titled('Dach decken') }
    let(:shed) { ticket_titled('Schuppen aufräumen') }
    let(:barn) { ticket_titled('Scheune lüften') }

    before { members!(actor, reader) }

    # A row about `ticket` with the payload the fanout writes for `action` (nil:
    # a payload without one), whose event happened `ago` before now.
    def row(ticket, action, ago:, read: false)
      at = ago.ago.change(usec: 0)
      payload = action ? { 'activity_id' => SecureRandom.uuid, 'action' => action, 'parameters' => {} } : {}
      Prosopite.pause do
        in_org do
          create(:notification, recipient: reader, organisation: organisation, notifiable: ticket, project: project,
                                actor: actor, event_type: 'system_message', payload: payload,
                                state: read ? 'read' : 'queued', read_at: read ? at : nil,
                                happened_at: at, first_event_at: at, last_event_at: at)
        end
      end
    end

    def by_title(data) = data.index_by { |entry| entry.dig('ticket', 'title') }

    it 'is quiet only when every unread row is, and follows the shown row when none is unread' do
      row(fence, 'assigned', ago: 3.hours)
      row(fence, 'description_changed', ago: 1.hour)
      row(gate, 'title_changed', ago: 2.hours)
      row(gate, 'description_changed', ago: 90.minutes)
      row(barn, nil, ago: 2.hours)
      row(barn, 'title_changed', ago: 100.minutes)
      row(roof, 'description_changed', ago: 4.hours, read: true)
      row(shed, 'description_changed', ago: 5.hours, read: true)
      row(shed, 'post_added', ago: 4.hours, read: true)

      shown = by_title(list(reader, bundle: 'subject'))

      quiet = shown.transform_values { |entry| [entry.dig('bundle', 'quiet'), entry.dig('line', 'quiet'), entry.dig('bundle', 'unread')] }
      expect(quiet).to eq(
        # An unread assignment under a later, quiet edit that speaks for the bundle.
        'Zaun streichen' => [false, true, 2],
        # Only quiet rows unread.
        'Tor richten' => [true, true, 2],
        # A quiet unread row beside one without an action: that one counts as loud.
        'Scheune lüften' => [false, true, 2],
        # Nothing unread: the shown row decides, quiet here ...
        'Dach decken' => [true, true, 0],
        # ... and loud here, though an older row is quiet.
        'Schuppen aufräumen' => [false, false, 0]
      )
    end

    it 'is not there without bundle=subject, while every row carries its line' do
      row(fence, 'assigned', ago: 3.hours)
      row(fence, 'description_changed', ago: 1.hour)

      data = list(reader)

      expect(data.size).to eq(2)
      expect(data).to all(satisfy { |entry| !entry.key?('bundle') })
      expect(data.pluck('line')).to eq([line('Quirin Beispiel hat die Beschreibung geändert', quiet: true),
                                        line('Quirin Beispiel hat das Ticket zugewiesen')])
    end
  end
end
