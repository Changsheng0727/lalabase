# frozen_string_literal: true

# Hands inbox rows to the push of their readers: one
# Notifications::PushDeliveryJob per row and push subscription of its
# recipient (PushSubscription, one per token, so a person with two signed-in
# devices gets two). One query (which recipients have a subscription), then the
# jobs in one enqueue; nothing else. Whether a row pushes at all, and whether
# its reader may still read it, is asked when the job runs
# (Notifications::PushDeliveryJob, Notifications::PushRule), never here.
#
# Two callers, both with the rows that are new to their reader or took a new
# event:
#   * Notifications::FanoutService#batch_broadcast, inside the transaction of
#     OutboxEvent#process!: new rows and rows an event folded into;
#   * Actors::PostToConversation, after its commit: the rows of a conversation
#     that are new to their reader AND the unread rows the post folded into
#     (ConversationNotifier::Outcome#folded), so a second message into an
#     unread conversation pushes too, while the web hears only of new rows.
#
# After the commit, always. A job is enqueued on a connection of its own
# (Solid Queue), so one enqueued inside the transaction stays when the
# transaction rolls back: a failed fanout would push rows that do not exist,
# and its retry would push them twice. So the query and the enqueue wait for
# the commit of every open transaction (ActiveRecord.after_all_transactions_commit)
# and are dropped with a rollback; without an open transaction they run at once.
#
# It raises nothing, ever: a push is a hint, and the notifications are written
# without it. Inside the fanout a raise would roll every notification of the
# event back (OutboxEvent#process!); after the commit of a message it would
# turn a written message into "not sent" (Notifications::AnnounceRows). A
# failure, a bug included, is reported (Rails.error, with the row ids and
# never an address) and the rows stay without a push.
#
# Entry point: call
module Notifications
  class PushAnnounce
    def self.call(rows:)
      new(rows: rows).call
    end

    def initialize(rows:)
      @rows = rows
    end

    def call
      @rows = @rows.select(&:channel_in_app?)
      ActiveRecord.after_all_transactions_commit { announce } if @rows.any?
      nil
    rescue StandardError => e
      report(e)
      nil
    end

    private

    def announce
      jobs = subscriptions_by_user.flat_map do |user_id, subscription_ids|
        @rows.select { |row| row.recipient_id == user_id }.flat_map do |row|
          subscription_ids.map do |subscription_id|
            Notifications::PushDeliveryJob.new(notification_id: row.id, push_subscription_id: subscription_id)
          end
        end
      end
      ActiveJob.perform_all_later(jobs) if jobs.any?
    rescue StandardError => e
      report(e)
    end

    # The one query: recipient id => the ids of their subscriptions.
    def subscriptions_by_user
      PushSubscription.where(user_id: @rows.map(&:recipient_id).uniq)
                      .pluck(:user_id, :id)
                      .group_by(&:first)
                      .transform_values { |pairs| pairs.map(&:last) }
    end

    def report(error)
      Rails.error.report(error, handled: true, severity: :warning, source: 'notifications.push_announce',
                                context: { notification_ids: Array(@rows).filter_map { |row| row.try(:id) } })
    end
  end
end
