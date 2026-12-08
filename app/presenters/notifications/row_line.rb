# frozen_string_literal: true

# The short line of a notification for a client of the token inbox
# (GET /api/v1/notifications and the MCP tool list_notifications; API 1.23,
# capability notifications.lines): `line` with `text`, `detail` and `quiet`.
#
#   text    who did what, in the reader's language and in the familiar form,
#           never with the number or the title of the subject (a client shows
#           those itself). The one who acted is named by the one name rule of
#           the inbox (Inbox::ActivityLine#actor_name).
#   detail  what the event says beyond that, or nil: the excerpt of a public
#           comment. Status and priority have none: their parameters hold the
#           stored value of a select field (an option key such as
#           "in_progress"), which the web turns into a label through the
#           project's definition (TicketAttributeDefinition#display_value).
#   quiet   an edit of a ticket that tells less than a comment or an
#           assignment (QUIET_ACTIONS). A client draws such a row quieter; it
#           is listed, counted and unread like every other row.
#
# A row about a ticket is worded by its event: payload['action'], the action of
# the activity the fanout copied (Notifications::FanoutService#build_payload).
# A grouped row carries the payload of its last event (RowEvents.fold!), so it
# speaks as that event. Every other row (a mention, a conversation, a document,
# an event of a project, a ticket action without words here) says what the web
# inbox says (Inbox::ActivityLine#who_did_what), without detail and never
# quiet: an event this class does not know is never put aside. Only the event
# types the web inbox has no short words for (EVENT_WORDS: a bulk change of
# tickets, the code index) have words here, because the inbox would name the
# type in English instead ("Tickets bulk changed").
#
# ONE owner of the quiet actions: QUIET_ACTIONS, the SQL a list of bundles counts
# with (.quiet_condition, Notifications::InboxQuery) and the rule of a bundle
# (.bundle_quiet?) all come from here.
#
# Nothing is loaded per row. Who an assignment named stands in the activity
# (activity.secondary), never in the payload (no personal data there,
# TicketTrackable). Notifications::Serializer.rows reads those people once per
# page for the rows .assignment_activity_ids names and hands them in, each with
# the organisation of its activity: a row names only an activity of its own
# organisation, though one page holds rows of several. "you" only
# when the reader is that person: an assignment reaches the ticket's watchers
# too (Notifications::FanoutService, "Recipients").
#
# Entry point: to_h
module Notifications
  class RowLine
    TICKET = 'Ticket'

    # Edits of a ticket a client may draw quieter (description, title, fields,
    # a generic change, the watchers).
    QUIET_ACTIONS = %w[description_changed title_changed custom_attributes_changed updated
                       subscriber_added subscriber_removed].freeze
    ASSIGNMENTS = %w[assigned unassigned].freeze
    # The actions of a ticket row that have words of their own (notifications.line.*).
    WORDED = (%w[post_added status_changed priority_changed moved created] + ASSIGNMENTS + QUIET_ACTIONS).freeze
    # The event types without short words in the web inbox
    # (views.organisations.notifications.event_short), worded here by type.
    EVENT_WORDS = %w[tickets_bulk_changed tickets_bulk_moved tickets_bulk_deleted index_completed index_failed].freeze
    # Two actions, one text.
    TEXT_KEYS = { 'subscriber_added' => 'subscribers_changed', 'subscriber_removed' => 'subscribers_changed' }.freeze

    class << self
      # The quiet rows as SQL over the row's own columns, for a count beside
      # others. NULL (a row without an action) counts as not quiet, never as
      # unknown: a NOT around it must not drop the row.
      # @return [Arel::Nodes::Node]
      def quiet_condition
        table = Notification.arel_table
        action = Arel::Nodes::InfixOperation.new('->>', table[:payload], Arel::Nodes.build_quoted('action'))
        quiet = Arel::Nodes::Grouping.new(table[:notifiable_type].eq(TICKET).and(action.in(QUIET_ACTIONS)))
        Arel::Nodes::NamedFunction.new('COALESCE', [quiet, Arel::Nodes::False.new])
      end

      # A bundle is quiet when every unread row in it is: an assignment never
      # becomes quieter because someone changed the description after it.
      # Without unread rows the row that speaks for the bundle decides.
      def bundle_quiet?(unread:, unread_loud:, shown:)
        unread.positive? ? unread_loud.zero? : shown
      end

      # The activities whose person the lines of these rows name.
      def assignment_activity_ids(notifications)
        notifications.filter_map do |notification|
          next unless ticket_row?(notification) && ASSIGNMENTS.include?(notification.payload['action'])

          notification.payload['activity_id'].presence
        end.uniq
      end

      def ticket_row?(notification)
        notification.notifiable_type == TICKET && notification.payload.is_a?(Hash)
      end
    end

    # @param viewer [User] whose inbox the row is in
    # @param people [Hash] activity id => { id:, name:, organisation_id: } of
    #   the person an assignment named and the organisation of that activity, as
    #   Serializer.rows read them (missing: not known)
    def initialize(notification, viewer:, people: {})
      @notification = notification
      @viewer = viewer
      @people = people
    end

    def to_h
      { text: text, detail: detail, quiet: quiet? }
    end

    def text
      return event_text unless worded?

      key = TEXT_KEYS.fetch(action, action)
      key = "#{key}.#{audience}" if ASSIGNMENTS.include?(action)
      I18n.t("notifications.line.#{key}", actor: Inbox::ActivityLine.new(@notification).actor_name, person: person&.fetch(:name))
    end

    def detail
      return unless worded? && action == 'post_added'

      excerpt = parameters['post_excerpt'].presence || @notification.payload['post_excerpt'].presence
      I18n.t('notifications.line.quoted', text: excerpt) if excerpt.is_a?(String)
    end

    def quiet?
      worded? && QUIET_ACTIONS.include?(action)
    end

    private

    def event_text
      words = Inbox::ActivityLine.new(@notification)
      return words.who_did_what unless EVENT_WORDS.include?(@notification.event_type.to_s)

      I18n.t("notifications.line.events.#{@notification.event_type}", actor: words.actor_name)
    end

    def worded?
      self.class.ticket_row?(@notification) && WORDED.include?(action)
    end

    def action
      @notification.payload['action'].to_s
    end

    def parameters
      stored = @notification.payload['parameters']
      stored.is_a?(Hash) ? stored : {}
    end

    def person
      found = @people[@notification.payload['activity_id']]
      found if found && found[:organisation_id] == @notification.organisation_id
    end

    def audience
      return :unnamed unless person

      person[:id] == @viewer&.id ? :you : :named
    end
  end
end
