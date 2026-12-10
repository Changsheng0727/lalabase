# frozen_string_literal: true

# JSON rows of inbox notifications, shared by GET /api/v1/notifications and the
# MCP tool list_notifications (D4). Expects rows loaded by InboxQuery, which
# preloads actor, organisation, project and notifiable, so a row normally never
# touches the database: the endpoint used to lazy-load the project per row, an
# N+1 the request spec now catches (Prosopite).
#
# Two guards sit in .rows, the entry both surfaces use, because neither surface
# has a tenant or a locale of its own (ActionController::API without switch_locale;
# the ToolCall's token mode runs without a tenant):
#   * each row is built under ITS organisation as tenant. A notifiable's `title`
#     is a method, not always a column: Document#title reads current_version, a
#     tenanted association, and require_tenant would raise NoTenantSet for the
#     whole page because of that one row.
#   * the sentence in `message` is rendered in the VIEWER's language. I18n.locale
#     is thread state a preceding web request leaves behind; without the guard
#     the sentence would come in whatever language the last request on this
#     Puma thread asked for. Inside a token request Api::TokenAuthenticatable
#     already wraps the whole action in the owner's locale (deliberately the
#     same rule twice: that wrap covers every text of the request, this one
#     keeps the serializer right for callers outside a request).
#
# Two keys exist for the MCP client: `message`, the sentence the in-app inbox
# shows (NotificationPresenter), and `ticket`, the id + number + title +
# project_id when the row is about a ticket: the exact address get_ticket
# takes next.
#
# The times of a row, one meaning each: `first_event_at` when its earliest
# event happened, `last_event_at` when its latest one happened (the time to
# show, and what `since` cuts on), `arrived_at` when that event reached the
# inbox (Notifications::RowEvents.arrival, what `arrived_since` cuts on).
# ⚠️ Not the columns of those names: `last_event_at` here is
# Notification#happened_at, `arrived_at` is the column last_event_at. The API
# kept its field when the column changed its meaning; the two times part when
# the fanout writes late. `arrived_at` came with API 1.16.0 and MCP 0.19.0.
#
# A row about a conversation is named by its event and by nothing of the
# conversation: `notifiable` carries the type and the id and never a title,
# there is no `project` (the project of a conversation is a label, and the
# reader may have no right on it) and no `ticket`, and the conversation itself
# is not read here. A conversation is not read through a token; its title and
# its messages are for the people in it, on its own page. Who gets the row at
# all is Notification.readable (the people who read the conversation). The
# payload of such a row holds ids only (Notifications::ConversationNotifier).
# Guard: spec/requests/api/conversation_notifications_spec.rb.
#
# A list of bundles (API 1.22, InboxQuery with bundle: 'subject') hands the
# counts of its page along: such a row is the newest event of its subject and
# carries `bundle`, how many listed notifications it stands for (`total`), how
# many of them are unread (`unread`) and the newest arrival among them
# (`arrived_at`, what the bundles are ordered by). `read` and `state` stay
# those of the one row that speaks for the bundle. A list of notifications has
# no such key. Since API 1.23 `bundle.quiet` says whether a client may draw the
# bundle quieter: every unread row in it is quiet, or, without unread rows, the
# row that speaks for it is (Notifications::RowLine.bundle_quiet?).
#
# Every row carries `line` (API 1.23, capability notifications.lines): the short
# line a client shows under the subject, {text, detail, quiet}, worded by
# Notifications::RowLine in the viewer's language. An assignment names its
# person, who stands in the activity and not in the payload: .rows reads them
# once per page (.assignees, two queries whatever the page holds), never per
# row.
#
# Entry point: rows
module Notifications
  class Serializer
    # @param viewer [User] whose inbox this is; decides the language of `message`
    #   and `line`, and who `line` calls "you"
    # @param bundles [Hash, nil] InboxQuery::Page#bundles of a list of bundles
    def self.rows(notifications, viewer:, bundles: nil, person_ref: Api::V1::PersonRef.names_only)
      I18n.with_locale(locale_for(viewer)) do
        people = assignees(notifications)
        person_ref.preload(notifications.map(&:actor))
        notifications.map do |notification|
          row(notification, viewer: viewer, people: people, bundle: bundles&.fetch(notification.id), person_ref: person_ref)
        end
      end
    end

    # One row. Without `people` an assignment's line names no person (.rows hands
    # them in); without `viewer` it never says "you". The actor carries a picture only
    # with a person_ref that has pictures, REST's (Api::V1::PersonRef).
    def self.row(notification, viewer: nil, people: {}, bundle: nil, person_ref: Api::V1::PersonRef.names_only)
      row = ActsAsTenant.with_tenant(notification.organisation) do
        new(person_ref: person_ref)
          .row(notification, line: Notifications::RowLine.new(notification, viewer: viewer, people: people).to_h)
      end
      return row unless bundle

      quiet = Notifications::RowLine.bundle_quiet?(unread: bundle[:unread], unread_loud: bundle[:unread_loud],
                                                   shown: row[:line][:quiet])
      row.merge(bundle: { total: bundle[:total], unread: bundle[:unread], arrived_at: bundle[:arrived_at].iso8601,
                          quiet: quiet })
    end

    # The person each assignment on the page named: activity id => { id:, name:,
    # organisation_id: }, the last of the activity, so that a row names only an
    # activity of its own organisation (RowLine#person).
    # One query over the activities of those rows (the person is their
    # secondary), one over the people. A deleted person is not named: one who is
    # soft-deleted and anonymized is left out by User's default scope
    # (SoftDeletable), and one who is gone has no row. The activities are read
    # without a tenant, as the rows were (InboxQuery): only those the rows name,
    # and only in the rows' organisations.
    def self.assignees(notifications)
      ids = Notifications::RowLine.assignment_activity_ids(notifications)
      return {} if ids.empty?

      named = ActsAsTenant.without_tenant do
        Activity.where(id: ids, organisation_id: notifications.map(&:organisation_id).uniq, secondary_type: 'User')
                .pluck(:id, :organisation_id, :secondary_id)
      end
      people = User.where(id: named.map(&:last).uniq).index_by(&:id)
      named.each_with_object({}) do |(activity_id, organisation_id, user_id), found|
        person = people[user_id]
        found[activity_id] = { id: person.id, name: person.display_name, organisation_id: organisation_id } if person
      end
    end
    private_class_method :assignees

    def self.locale_for(viewer)
      viewer&.language_preference.presence || I18n.default_locale
    end

    def initialize(person_ref: Api::V1::PersonRef.names_only)
      @person_ref = person_ref
    end

    def row(notification, line:)
      {
        id: notification.id,
        event_type: notification.event_type,
        state: notification.state,
        priority: notification.priority,
        read: notification.read_at.present?,
        read_at: notification.read_at&.iso8601,
        group_count: notification.group_count,
        message: NotificationPresenter.new(notification).message,
        line: line,
        actor: actor(notification),
        organisation: { id: notification.organisation_id, name: notification.organisation&.name },
        project: project(notification),
        ticket: ticket(notification),
        notifiable: notifiable(notification),
        payload: notification.payload,
        first_event_at: notification.first_event_at.iso8601,
        last_event_at: notification.happened_at.iso8601,
        arrived_at: notification.last_event_at.iso8601,
        created_at: notification.created_at.iso8601
      }
    end

    private

    def actor(notification)
      return nil unless notification.actor_id

      @person_ref.call(notification.actor, id: notification.actor_id)
    end

    # The row's own project, never the subject's, and none for a conversation
    # (Notification#label_project).
    def project(notification)
      project = notification.label_project
      project && { id: project.id, name: project.name }
    end

    def ticket(notification)
      return nil if conversation?(notification)

      subject = notification.notifiable
      return nil unless subject.is_a?(Ticket)

      { id: subject.id, number: subject.number, title: subject.title, project_id: subject.project_id }
    end

    # A defunct reference (the notifiable was deleted) keeps type + id and answers
    # a nil title: the preload simply finds nothing, no exception to rescue.
    def notifiable(notification)
      return nil unless notification.notifiable_id
      return untitled(notification) if conversation?(notification)

      subject = notification.notifiable
      untitled(notification).merge(title: subject.respond_to?(:title) ? subject.title : nil)
    end

    def untitled(notification)
      { type: notification.notifiable_type, id: notification.notifiable_id, title: nil }
    end

    # Asked of the row, not of its subject: the subject is not loaded for it.
    def conversation?(notification)
      notification.notifiable_type == Notification::CONVERSATION_TYPE
    end
  end
end
