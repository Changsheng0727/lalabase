# frozen_string_literal: true

require 'rails_helper'

# What:  the sentence of a notification (NotificationPresenter#message, `message` on
#        GET /api/v1/notifications and in the MCP tool list_notifications) finds the
#        values the fanout stores under payload['parameters'].
# Why:   Notifications::FanoutService#build_payload writes {activity_id, action,
#        parameters}, but the sentence looked for `excerpt`, `ticket` and `status` at the
#        top of the payload, so every comment, assignment, status and priority fell back
#        to "… performed an action on …".
# How:   the ticket tracks the event itself, the real fanout writes the watcher's row, and
#        the sentence is read in German and in English. Only the German sentences name
#        these values (the English ones name the subject alone and never fell back). A
#        change of the description has no sentence of its own and still falls back.
RSpec.describe NotificationPresenter, 'values from the payload parameters', :ci_guard do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:ticket) { create(:ticket, project: project, organisation: organisation, title: 'Dachrinne reinigen') }
  let(:actor) { create(:user, first_name: 'Quirin', last_name: 'Beispiel') }
  let(:watcher) { create(:user, first_name: 'Lea', last_name: 'Leser') }
  let(:assignee) { create(:user, first_name: 'Berta', last_name: 'Beispiel') }
  let(:subject_name) { "##{ticket.number} Dachrinne reinigen" }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause do
      [actor, watcher, assignee].each do |user|
        create(:membership, user: user, organisation: organisation)
        create(:project_permission, user: user, project: project, tickets_access: :read_write)
      end
      NotificationSubscription.create!(user: watcher, subscribable: ticket, mode: :follow)
    end
    Current.user = actor
  end

  after do
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  # The watcher's row of the activity, written by the real fanout.
  def row_of(activity)
    outbox = create(:outbox_event, organisation: organisation, activity: activity,
                                   event_type: Notifications::Constants.derive_event_type(activity.key, activity.action),
                                   payload: activity.parameters)
    Prosopite.pause { Notifications::FanoutService.new(outbox).call }
    Notification.where(recipient: watcher, notifiable: ticket).order(:created_at).last.tap do |row|
      expect(row.payload).to include('activity_id' => activity.id, 'action' => activity.action)
      expect(row.payload['parameters']).to eq(activity.parameters)
    end
  end

  def latest(action)
    Activity.where(trackable: ticket, action: action).order(:created_at).last
  end

  def sentences(row)
    %i[de en].index_with { |locale| I18n.with_locale(locale) { described_class.new(row).message } }
  end

  def fallbacks
    %i[de en].index_with do |locale|
      I18n.t('notifications.fallback_message', locale: locale, actor: 'Quirin Beispiel', subject: subject_name)
    end
  end

  it 'words a public comment with its excerpt' do
    Prosopite.pause do
      Actors::SavePost.call(ticket: ticket, params: { content: 'Die Leiter steht im Schuppen' }, current_user: actor)
    end

    expect(sentences(row_of(latest('post_added')))).to eq(
      de: 'Quirin Beispiel hat kommentiert: Die Leiter steht im Schuppen',
      en: "Quirin Beispiel added a comment to #{subject_name}"
    )
  end

  it 'words an assignment with the ticket' do
    Prosopite.pause { ticket.track_assignee_added(assignee) }

    expect(sentences(row_of(latest('assigned')))).to eq(
      de: "Quirin Beispiel hat Ihnen ein Ticket zugewiesen: #{subject_name}",
      en: "Quirin Beispiel assigned #{subject_name} to you"
    )
  end

  it 'words a withdrawn assignment with the ticket' do
    Prosopite.pause { ticket.track_assignee_removed(assignee) }

    expect(sentences(row_of(latest('unassigned')))).to eq(
      de: "Quirin Beispiel hat die Zuweisung entfernt: #{subject_name}",
      en: "Quirin Beispiel removed your assignment from #{subject_name}"
    )
  end

  it 'words a status change with the new status and the ticket' do
    Prosopite.pause { ticket.update!(custom_attributes: ticket.custom_attributes.merge('status' => 'in_progress')) }

    expect(sentences(row_of(latest('status_changed')))).to eq(
      de: "Quirin Beispiel hat den Status geändert zu in_progress: #{subject_name}",
      en: "Quirin Beispiel changed the status of #{subject_name}"
    )
  end

  it 'words a priority change with the ticket' do
    Prosopite.pause { ticket.update!(custom_attributes: ticket.custom_attributes.merge('priority' => 'high')) }

    expect(sentences(row_of(latest('priority_changed')))).to eq(
      de: "Ticket Priorität geändert: #{subject_name} von Quirin Beispiel",
      en: "Quirin Beispiel changed the priority of #{subject_name}"
    )
  end

  it 'falls back for none of these five in either language, and still does for a changed description' do
    Prosopite.pause do
      Actors::SavePost.call(ticket: ticket, params: { content: 'Ein Kommentar' }, current_user: actor)
      ticket.track_assignee_added(assignee)
      ticket.track_assignee_removed(assignee)
      ticket.update!(custom_attributes: ticket.custom_attributes.merge('status' => 'done', 'priority' => 'low'))
    end
    worded = Prosopite.pause do
      %w[post_added assigned unassigned status_changed priority_changed].map { |action| row_of(latest(action)) }
    end

    Prosopite.pause { ticket.update!(content: 'Eine neue Beschreibung') }
    described = row_of(latest('description_changed'))

    # Six rows loaded one by one: their actor and ticket are read per row here, by
    # this example, not by a list (the list preloads them; notification_lines_spec.rb).
    read = Prosopite.pause { (worded + [described]).map { |row| sentences(row) } }

    read.first(5).each do |sentence|
      expect(sentence[:de]).not_to eq(fallbacks[:de])
      expect(sentence[:en]).not_to eq(fallbacks[:en])
    end
    expect(read.last).to eq(fallbacks)
  end

  it 'still falls back for a private comment, which stores no excerpt' do
    Prosopite.pause do
      Actors::SavePost.call(ticket: ticket, params: { content: 'Nur für uns', is_private: true }, current_user: actor)
    end
    activity = latest('post_added')
    row = create(:notification, recipient: watcher, organisation: organisation, project: project, notifiable: ticket,
                                actor: actor, event_type: 'ticket_commented', channel: 'in_app',
                                payload: { 'activity_id' => activity.id, 'action' => 'post_added',
                                           'parameters' => activity.parameters })

    expect(activity.parameters).not_to have_key('post_excerpt')
    expect(sentences(row)).to eq(de: fallbacks[:de], en: "Quirin Beispiel added a comment to #{subject_name}")
  end

  it 'keeps a value written at the top of an older payload' do
    row = create(:notification, recipient: watcher, organisation: organisation, project: project, notifiable: ticket,
                                actor: actor, event_type: 'ticket_commented', channel: 'in_app',
                                payload: { 'excerpt' => 'Oben', 'parameters' => { 'post_excerpt' => 'Unten' } })
    older = create(:notification, recipient: watcher, organisation: organisation, project: project, notifiable: ticket,
                                  actor: actor, event_type: 'ticket_commented', channel: 'in_app',
                                  payload: { 'post_excerpt' => 'Ganz alt' })

    expect(sentences(row)[:de]).to eq('Quirin Beispiel hat kommentiert: Oben')
    expect(sentences(older)[:de]).to eq('Quirin Beispiel hat kommentiert: Ganz alt')
  end
end
