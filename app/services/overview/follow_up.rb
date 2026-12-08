# frozen_string_literal: true

# Tickets the viewer waits for, for the overview widget "Nachfassen"
# (Overview::FollowUpComponent; plan of the overview, section 5.5): a ticket
#
#   * the viewer created, or follows (NotificationSubscription), and has not muted,
#   * that is open (Tickets::OpenWork: readable, neither done nor parked),
#   * that is assigned to somebody, and not to the viewer,
#   * and that nobody touched for FOLLOW_UP_AFTER_DAYS days (tickets.updated_at, which a
#     comment and a booking move as well).
#
# The longest silent ticket first. For a person who works alone the list is always empty.
#
# Called "Nachfassen" / "Follow up" and never "wartet": that word belongs to the relations
# between tickets (Tickets::Waiting), and this list reads none of them.
#
# Entry point: rows, total
module Overview
  class FollowUp
    FOLLOW_UP_AFTER_DAYS = 5

    def initialize(user:, open_work:, limit:, now: Time.current)
      @user = user
      @open_work = open_work
      @limit = limit
      @now = now
    end

    def rows
      @rows ||= tickets.includes(:project, :assignees).order(updated_at: :asc, id: :asc).limit(limit).to_a
    end

    def total
      @total ||= tickets.count
    end

    # Whole days since the ticket was last touched.
    def silent_days(ticket)
      ((now - ticket.updated_at) / 1.day).floor
    end

    private

    attr_reader :user, :open_work, :limit, :now

    def tickets
      subscriptions = NotificationSubscription.for_tickets.where(user_id: user.id)
      assigned = TicketAssignment.select(:ticket_id)

      open_work.open
               .and(Ticket.where(creator_id: user.id).or(Ticket.where(id: subscriptions.following.select(:subscribable_id))))
               .where.not(id: subscriptions.muted.select(:subscribable_id))
               .where(id: assigned)
               .where.not(id: assigned.where(user_id: user.id))
               .where(updated_at: ..(now - FOLLOW_UP_AFTER_DAYS.days))
    end
  end
end
