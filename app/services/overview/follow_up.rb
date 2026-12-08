# frozen_string_literal: true

# Tickets the viewer waits for, for the overview widget "Nachfassen"
# (Overview::FollowUpComponent; plan of the overview, section 5.5): a ticket
#
#   * the viewer follows: a follow row of NotificationSubscription, what the bell of the ticket
#     shows as on. Creating a ticket makes one while the person follows what they create; muting
#     or switching the bell off turns it into a mute row or removes it. A ticket the viewer
#     created and does not follow (the bell off, or an import, which subscribes nobody) is not
#     listed. One row per person and ticket (idx_subscription_uniqueness), so a muted ticket has
#     no follow row.
#   * that is open (Tickets::OpenWork: readable, neither done nor parked),
#   * that is assigned to somebody with an account, and not to the viewer,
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
      following = NotificationSubscription.for_tickets.following.where(user_id: user.id)
      # A deleted account keeps its assignment rows; User's default scope leaves it out.
      assigned = TicketAssignment.where(user_id: User.select(:id)).select(:ticket_id)

      open_work.open
               .where(id: following.select(:subscribable_id))
               .where(id: assigned)
               .where.not(id: assigned.where(user_id: user.id))
               .where(updated_at: ..(now - FOLLOW_UP_AFTER_DAYS.days))
    end
  end
end
