# frozen_string_literal: true

# Which inbox rows are worth a push to the clients of their reader. A push
# interrupts a person, so only what asks something of them pushes:
#
#   pushes          a comment on a ticket, a message in a conversation, an
#                   assignment to the reader, a mention
#   does not push   an assignment to somebody else, a withdrawn assignment,
#                   status, priority, a move, a new ticket, the quiet edits
#                   (Notifications::RowLine::QUIET_ACTIONS), the events of a
#                   project, the code index, every kind this class does not
#                   know, and what the reader did themselves
#
# A row about a ticket is judged by the action of its last event
# (payload['action']), as Notifications::RowLine words it: a grouped row
# carries the payload of its last event (RowEvents.fold!). What is quiet is
# asked of RowLine (#quiet?), never decided here a second time, so a new quiet
# action stops pushing with the constant. Which row names a person is asked of
# RowLine as well (.assignment_activity_ids); the person stands in the
# activity (activity.secondary), never in the payload, and is read the way
# Notifications::Serializer.rows reads them: only an activity of the row's own
# organisation.
#
# Asked only when a push is about to be sent (Notifications::PushDeliveryJob),
# never in the fanout.
#
# Entry point: push?
module Notifications
  class PushRule
    # The actions of a ticket row that push (the event's action, as
    # Notifications::FanoutService#build_payload copies it).
    COMMENT = 'post_added'
    ASSIGNMENT = 'assigned'

    def self.push?(row:, reader:)
      new(row: row, reader: reader).push?
    end

    def initialize(row:, reader:)
      @row = row
      @reader = reader
    end

    def push?
      !kind.nil?
    end

    # :comment, :message, :assignment, :mention, or nil when the row does not push.
    def kind
      return nil if own_action? || quiet?
      return :message if message?
      return :mention if @row.event_type.to_s == Notifications::Constants::EVENT_TYPE_MENTION
      return nil unless Notifications::RowLine.ticket_row?(@row)

      case @row.payload['action']
      when COMMENT then :comment
      when ASSIGNMENT then to_reader? ? :assignment : nil
      end
    end

    private

    # The fanout and the conversation write no row for whoever acted; a row
    # that names the reader as its actor all the same says nothing new to them.
    def own_action?
      @row.actor_id.present? && @row.actor_id == @reader.id
    end

    def quiet?
      Notifications::RowLine.new(@row, viewer: @reader).quiet?
    end

    def message?
      @row.notifiable_type == Notification::CONVERSATION_TYPE &&
        @row.event_type.to_s == Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED
    end

    # The person the assignment named is the reader. One query, for this row only.
    def to_reader?
      activity_id = Notifications::RowLine.assignment_activity_ids([@row]).first
      return false unless activity_id

      ActsAsTenant.without_tenant do
        Activity.where(id: activity_id, organisation_id: @row.organisation_id, secondary_type: 'User',
                       secondary_id: @reader.id).exists?
      end
    end
  end
end
