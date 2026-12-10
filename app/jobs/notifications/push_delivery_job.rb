# frozen_string_literal: true

module Notifications
  # Sends one push: one inbox row to one push subscription
  # (Notifications::PushAnnounce enqueues it after the commit that wrote the
  # row). Everything is asked again when it runs, in this order, because the
  # job may run long after the row was written and a retry later still:
  #
  #   1. the instance sends push (SystemSetting push_delivery_enabled)
  #   2. the subscription is still there
  #   3. its token is valid (not revoked, not expired), may still write (a
  #      read-only token gets no push, and its client could not remove the
  #      subscription any more) and its person may sign in (Devise's rule, as
  #      Api::TokenAuthenticatable asks it)
  #   4. the token reads the row (Notifications::InboxQuery.row with the
  #      token's reach: the person's row, within the reach, still readable)
  #   5. the row is in the app, unread and not archived
  #   6. the row pushes (Notifications::PushRule)
  #   7. the address is still allowed (Notifications::PushEndpoint): a listed
  #      host, and one that leads to a public address
  #
  # Any no stops the job quietly: nothing is sent, nothing is retried. Then
  # Notifications::PushClient posts, and the answer decides (RFC 8030, the push
  # relay's table):
  #
  #   201                   delivered: last_delivered_at, the failures reset
  #   404, 410              the device is gone: the subscription is deleted
  #   429, 5xx, a timeout   tried again (RETRY_ATTEMPTS in all, waiting
  #   or a failed connect   longer each time); the last one counts a failure.
  #                         A failed connect is any system error on the way
  #                         but LOCAL_FAULTS, which fail the job as a bug does
  #   anything else         (400, 413, a redirect, ...) not tried again:
  #                         reported, and counted as a failure
  #   no public address     not sent, tried again like a failed connect: a
  #                         failed name lookup looks the same as an inner
  #                         address, and a lookup may fail for a moment
  #
  # A failure counts on the subscription (failed_attempts, first_failed_at:
  # the first failure since the last delivery).
  # Notifications::PushSubscriptionPurgeJob removes an address that only
  # failed for its FAILING_FOR.
  #
  # The log names the subscription, the outcome and the status, never the
  # address (it names the device) and nothing of the row. The arguments are
  # ids for the same reason: Active Job logs them.
  class PushDeliveryJob < ApplicationJob
    queue_as :notifications

    # One push at a time on the instance. Pushes run in the same worker
    # threads as every other job (config/queue.yml takes all queues), the
    # fanout that writes every inbox row among them. A relay that takes the
    # connection and never answers holds a thread up to the client's limits on
    # every attempt; with the limit it holds one, and the other pushes wait
    # blocked instead of taking the rest. The lock outlives the longest attempt
    # (name lookup 3 s, open and TLS 4 s each, read 8 s); Solid Queue gives it
    # back when it fails the jobs of a worker that died.
    limits_concurrency to: 1, key: 'relay', duration: 1.minute, on_conflict: :block

    RETRY_ATTEMPTS = 5

    # System errors that are a fault of this server, not of the relay or the
    # way to it: out of file descriptors or memory. They fail the job as a bug
    # does (seen, and not counted against the subscription). Every other
    # SystemCallError is a failed connect: Faraday's adapter wraps only a list
    # of socket errors into ConnectionFailed, and the rest come through bare
    # (a host or network that is down, no IPv6 on this host, a firewall that
    # refuses), from Net::HTTP and from Lalabase::Llm::AddressRace alike.
    LOCAL_FAULTS = [Errno::EMFILE, Errno::ENFILE, Errno::ENOMEM].freeze

    # The relay or the way to it is busy or away for now (429, 5xx, a timeout,
    # a failed connect, a system error but LOCAL_FAULTS, a host that led to no
    # public address). Its text is the status or the class of the error,
    # never the address, and it carries no cause (whose text may name it).
    class RelayUnavailable < StandardError; end
    # An answer that is neither a delivery nor worth another try, as Rails.error
    # carries it. Its text is the status.
    class RelayRefused < StandardError; end
    # Anything else the client raised: a bug, raised with the class and the
    # backtrace of the error and without its text or the error itself as cause,
    # so the failed job holds no address.
    class DeliveryFailed < StandardError; end

    retry_on RelayUnavailable, wait: :polynomially_longer, attempts: RETRY_ATTEMPTS do |job, error|
      job.count_failure(outcome: :given_up, detail: error.message)
    end

    # A job whose tenant was deleted before it ran: there is nobody to tell.
    discard_on ActiveJob::DeserializationError

    def perform(notification_id:, push_subscription_id:)
      @notification_id = notification_id
      @push_subscription_id = push_subscription_id
      reason = refusal
      return log(:skipped, reason) if reason

      deliver
    end

    # Called by retry_on once the last attempt failed too.
    def count_failure(outcome:, detail: nil)
      now = Time.current
      PushSubscription.where(id: push_subscription_id)
                      .update_all(['failed_attempts = failed_attempts + 1, first_failed_at = COALESCE(first_failed_at, ?), ' \
                                   'updated_at = ?', now, now])
      log(outcome, detail)
    end

    private

    # Why the row is not sent now, or nil. Asked in the order of the header.
    def refusal
      return :switched_off unless SystemSetting.push_delivery_enabled?
      return :no_subscription unless subscription
      return :token_ended unless token&.active?
      return :token_read_only if token.read_only?
      return :no_sign_in unless person
      return :not_readable unless row
      return :not_unread unless row.channel_in_app? && row.unread?
      return :rule unless Notifications::PushRule.push?(row: row, reader: person)

      nil
    end

    def deliver
      unless endpoint_check.valid?
        raise RelayUnavailable, 'not_public' if endpoint_check.reason == :not_public

        return count_failure(outcome: :address_refused, detail: endpoint_check.reason)
      end

      answer(post)
    end

    # The status of the answer. An address that led inward at the socket
    # (nothing was written then) is tried again, as before the post. So is a
    # system error on the way (a failed connect), unless it is one of
    # LOCAL_FAULTS: those fail the job.
    def post
      Notifications::PushClient.call(endpoint: endpoint_check.endpoint, row_id: row.id)
    rescue Lalabase::Llm::PublicEndpointAdapter::EndpointNotPublicError
      raise RelayUnavailable, 'not_public'
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed, Faraday::SSLError => e
      raise RelayUnavailable, e.class.name, e.backtrace, cause: nil
    rescue SystemCallError => e
      raise DeliveryFailed, e.class.name, e.backtrace, cause: nil if LOCAL_FAULTS.include?(e.class)

      raise RelayUnavailable, e.class.name, e.backtrace, cause: nil
    rescue StandardError => e
      raise DeliveryFailed, e.class.name, e.backtrace, cause: nil
    end

    def answer(status)
      case status
      when 201 then delivered
      when 404, 410 then gone(status)
      when 429, 500..599 then raise RelayUnavailable, "status #{status}"
      else refused(status)
      end
    end

    def delivered
      now = Time.current
      PushSubscription.where(id: push_subscription_id)
                      .update_all(last_delivered_at: now, failed_attempts: 0, first_failed_at: nil, updated_at: now)
      log(:delivered, 201)
    end

    def gone(status)
      PushSubscription.where(id: push_subscription_id).delete_all
      log(:gone, status)
    end

    # A request the relay will not take, sent again, gets the same answer.
    def refused(status)
      Rails.error.report(RelayRefused.new("status #{status}"), handled: true, severity: :warning,
                                                               source: 'notifications.push_delivery',
                                                               context: { push_subscription_id: push_subscription_id,
                                                                          status: status })
      count_failure(outcome: :refused, detail: status)
    end

    def push_subscription_id
      @push_subscription_id || arguments.first&.fetch(:push_subscription_id, nil)
    end

    def subscription
      return @subscription if defined?(@subscription)

      @subscription = PushSubscription.includes(:personal_access_token).find_by(id: push_subscription_id)
    end

    def token
      subscription.personal_access_token
    end

    # The person of the token, while they may sign in: nil for an erased one
    # (User's default scope leaves them out), one who is locked or may not
    # sign in for another reason, and for a token that is not theirs.
    def person
      return @person if defined?(@person)

      user = token.user
      @person = user if user&.active_for_authentication? && user.id == subscription.user_id
    end

    def row
      return @row if defined?(@row)

      @row = Notifications::InboxQuery.row(user: person, reach: token.reach, id: @notification_id)
    end

    def endpoint_check
      @endpoint_check ||= Notifications::PushEndpoint.call(endpoint: subscription.endpoint)
    end

    def log(outcome, detail)
      Rails.logger.info("[PushDelivery] subscription=#{push_subscription_id} outcome=#{outcome}#{" detail=#{detail}" if detail}")
    end
  end
end
