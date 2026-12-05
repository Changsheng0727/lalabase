# frozen_string_literal: true

# The kinds a client narrows the token inbox by (GET /api/v1/notifications,
# kinds[], capability notifications.filters, API 1.17): the ONE owner of
# "which rows are of kind X". Five kinds, alternatives of one choice:
#
#   mention     the event type mention
#   assignment  ticket_assigned and ticket_unassigned (a withdrawn assignment too)
#   comment     ticket_commented
#   status      ticket_status_changed
#   meeting     what the inbox shows as a meeting (Inbox::RowKind): a row about a
#               meeting, or an event of a project whose payload names a meeting as
#               its object (ProjectTrackable#track_meeting_*)
#
# Every other event type is of no kind and shows only without kinds[]. There is
# no kind for a conversation: it has a place of its own, and a client that asks
# for one gets the 400 of every unknown kind (InboxQuery#parse_kinds).
#
# Event types come from Notifications::Constants and the meeting rows from
# Inbox::RowKind, read and not copied: a new object in RowKind::PROJECT_OBJECTS
# moves the meeting rule with it. The condition is SQL over columns of the row
# (event_type, notifiable_type, payload), so nothing is loaded and the counts of
# the page come from the same statement as its rows.
#
# Entry point: condition
module Notifications
  class Kinds
    EVENT_TYPES = {
      'mention' => [Constants::EVENT_TYPE_MENTION],
      'assignment' => [Constants::EVENT_TYPE_TICKET_ASSIGNED, Constants::EVENT_TYPE_TICKET_UNASSIGNED],
      'comment' => [Constants::EVENT_TYPE_TICKET_COMMENTED],
      'status' => [Constants::EVENT_TYPE_TICKET_STATUS_CHANGED]
    }.freeze

    # Kinds named by what the row is about (the type Inbox::RowKind gives it), not by its event.
    SUBJECTS = { 'meeting' => 'Meeting' }.freeze

    NAMES = (EVENT_TYPES.keys + SUBJECTS.keys).freeze

    # A text in the payload counts as named when it holds a character that is not
    # white space (Ruby's `present?` on a String, which RowKind asks).
    NAMED = '[^[:space:]]'

    # @param kinds [Array<String>] known names (InboxQuery has refused the others)
    # @return [Arel::Nodes::Node] the rows of any of the kinds
    def self.condition(kinds)
      kinds.map { |kind| of(kind) }.reduce { |all, one| all.or(one) }
    end

    def self.of(kind)
      return table[:event_type].in(EVENT_TYPES.fetch(kind)) if EVENT_TYPES.key?(kind)

      about(SUBJECTS.fetch(kind))
    end
    private_class_method :of

    # A row about `type` itself, or an event of a project whose payload names an
    # object of `type` first, in the order of Inbox::RowKind::PROJECT_OBJECTS
    # (Inbox::RowKind.project_object takes the first key that is present).
    def self.about(type)
      keys = Inbox::RowKind::PROJECT_OBJECTS.keys
      key = Inbox::RowKind::PROJECT_OBJECTS.key(type)
      own = table[:notifiable_type].eq(type)
      return own unless key

      earlier = keys.take(keys.index(key)).map { |other| named(other).not }
      project_event = [table[:notifiable_type].eq(Notification::PROJECT_EVENT_TYPE), *earlier, named(key)]
      own.or(Arel::Nodes::Grouping.new(project_event.reduce { |all, one| all.and(one) }))
    end
    private_class_method :about

    # COALESCE: a key the payload lacks is NULL, and NOT NULL would drop the row.
    def self.named(key)
      parameters = Arel::Nodes::InfixOperation.new('->', table[:payload], Arel::Nodes.build_quoted('parameters'))
      text = Arel::Nodes::Grouping.new(Arel::Nodes::InfixOperation.new('->>', parameters, Arel::Nodes.build_quoted(key)))
      Arel::Nodes::NamedFunction.new('COALESCE', [Arel::Nodes::Regexp.new(text, Arel::Nodes.build_quoted(NAMED)),
                                                  Arel::Nodes::False.new])
    end
    private_class_method :named

    def self.table = Notification.arel_table
    private_class_method :table
  end
end
