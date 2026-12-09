# frozen_string_literal: true

module Notifications
  # Removes the push subscriptions that can no longer receive anything. Daily,
  # from config/recurring.yml.
  #
  # * The token is dead: revoked (by its owner, a sign-out, a password change,
  #   or to make room for a newer device, PersonalAccessToken
  #   .make_room_for_app_session!) or expired. A token ends without a callback,
  #   by update_all or by time alone, so nothing removed its subscription then.
  # * The token may only read by now: its owner can switch a token to
  #   read-only, and such a token gets no push and may not remove its
  #   subscription itself (Notifications::PushDeliveryJob skips it meanwhile).
  # * The address only failed for FAILING_FOR: the first failure in a row is
  #   older than that and nothing was delivered since.
  #
  # delete_all: the rows have no callbacks and nothing hangs on them. The log
  # line names counts only, never an address.
  class PushSubscriptionPurgeJob < ApplicationJob
    queue_as :default

    FAILING_FOR = 14.days

    def perform
      writable = PersonalAccessToken.active.where(read_only: false)
      dead = PushSubscription.where.not(personal_access_token_id: writable.select(:id)).delete_all
      failing = failing_since(FAILING_FOR.ago).delete_all
      return if (dead + failing).zero?

      Rails.logger.info("[PushSubscriptionPurge] removed #{dead} of dead or read-only tokens, #{failing} failing since #{FAILING_FOR.inspect}")
    end

    private

    def failing_since(moment)
      table = PushSubscription.arel_table
      PushSubscription.where(table[:first_failed_at].lt(moment))
                      .where(table[:last_delivered_at].eq(nil).or(table[:last_delivered_at].lt(table[:first_failed_at])))
    end
  end
end
