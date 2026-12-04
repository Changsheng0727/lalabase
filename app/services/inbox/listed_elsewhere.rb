# frozen_string_literal: true

# Which inbox rows are shown in a place of their own instead of the lists of the
# notifications: a row about a conversation, in an organisation where
# conversations are switched on. There the conversation stands under "Nachrichten"
# with a count of its own, and the same row in the list of the notifications
# would be the same message twice. Where conversations are off there is one
# place, and the row stays in it.
#
# The ONE owner of that question, for lists, counts, bulk actions and the banner
# alike, so they cannot disagree about which rows those are:
#   - the seam of both inbox lists (Inbox::MasterListPresenter.narrow)
#   - the counts and the stamp above the organisations (Notifications::InboxQuery)
#   - the actions on "everything" and stats of an organisation's inbox
#   - the banner of a new row (Notifications::BroadcastService)
#   - the two numbers of one organisation (Notifications::UnreadSplit asks .in?)
#
# It decides where a row is LISTED, never who may read it: that stays the rule of
# the data (Notification.readable). The row keeps existing, the lane of a
# conversation and the token inbox read it as before, and everything that counts
# both on purpose (the organisation switcher, the level rows above the
# organisations, the cockpit) does not ask here.
#
# Entry point: organisation_ids
# Entry point: in?
# Entry point: without
# Entry point: condition
# Entry point: row?
module Inbox
  class ListedElsewhere
    # The types of a row that has a place of its own where that place is
    # switched on. Not Notifications::Constants::PREFERENCE_HIDDEN_EVENT_TYPES:
    # that list says which event types the preferences page leaves out, whatever
    # the switch says.
    TYPES = [Notification::CONVERSATION_TYPE].freeze

    class << self
      # The ids of the organisations, among those given, whose rows of TYPES are
      # listed elsewhere. Takes records the caller holds already and reads
      # nothing, whatever the switch of the instance says: a page above the
      # organisations asks once per request, never per row.
      def organisation_ids(organisations:)
        organisations.select { |organisation| in?(organisation) }.map(&:id)
      end

      # Whether such rows are listed elsewhere in this organisation: the switch
      # of the conversations, asked of the organisation it opens.
      def in?(organisation)
        organisation.present? && Conversations.enabled_in?(organisation)
      end

      # The relation without the rows that are listed elsewhere in these
      # organisations. No organisation: the relation as it came.
      def without(relation, organisation_ids:)
        ids = Array(organisation_ids)
        return relation if ids.empty?

        relation.where(condition(organisation_ids: ids).not)
      end

      # "This row is listed elsewhere", as a condition on notifications, for a
      # caller that counts both sides in one query. The type is compared so that
      # the answer is never NULL: a row without a type is no such row, and
      # negated it stays in the list.
      def condition(organisation_ids:)
        table = Notification.arel_table
        of_type = TYPES.map { |type| table[:notifiable_type].is_not_distinct_from(type) }.reduce(:or)
        Arel::Nodes::Grouping.new(of_type).and(table[:organisation_id].in(Array(organisation_ids)))
      end

      # Whether this one row is listed elsewhere: its type, and the switch of
      # its organisation. The organisation is loaded only while the switch of
      # the instance is off.
      def row?(notification)
        TYPES.include?(notification.notifiable_type) && Conversations.enabled_in? { notification.organisation }
      end
    end
  end
end
