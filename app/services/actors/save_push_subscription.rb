# frozen_string_literal: true

module Actors
  # Saves where the client of an access token hears about new notifications
  # (PUT /api/v1/push_subscription): the Web Push address it names for the
  # token it calls with.
  #
  # One subscription per token and one per address. In one transaction it
  # removes the token's earlier subscription and every subscription of another
  # token that names the same address, then writes the new one. So a device that
  # signs in under another token takes its address along, and whoever used the
  # device before gets nothing more on it. The same address again for the same
  # token keeps the subscription and forgets its failures: the client that
  # names it is there (Notifications::PushSubscriptionPurgeJob removes an
  # address that only failed).
  #
  # Refused before anything is written: push switched off on the instance
  # (code :push_disabled, SystemSetting push_delivery_enabled) and an address
  # Notifications::PushEndpoint does not allow (code :invalid_endpoint, its
  # reason in the token owner's language, never the address itself). The host
  # lookup of that check runs before any lock is taken.
  #
  # Two saves at once for the same token or the same address wait for each
  # other (an advisory lock on each, taken in one order); the later one wins.
  #
  # The token is the caller's own by construction: it authenticated the
  # request. A token of another account raises when the actor is made, outside
  # the error mapping, like Actors::RevokeAppSession.
  class SavePushSubscription < BaseActor
    def initialize(current_user:, token:, endpoint:)
      super()
      raise ArgumentError, 'the token belongs to another account' unless token.user_id == current_user.id

      @current_user = current_user
      @token = token
      @endpoint = endpoint
    end

    def perform
      refuse(:push_disabled, 'push_disabled') unless SystemSetting.push_delivery_enabled?

      checked = Notifications::PushEndpoint.call(endpoint: @endpoint)
      refuse(:invalid_endpoint, checked.reason) unless checked.valid?

      save(checked.endpoint)
    end

    def record
      @subscription
    end

    private

    # The reason in the caller's language, never the address itself.
    def refuse(code, reason)
      raise ActorError.new([I18n.t("services.notifications.push_endpoint.#{reason}")], code: code)
    end

    def save(endpoint)
      digest = PushSubscription.digest(endpoint)
      lock(digest)

      @subscription = PushSubscription.find_by(personal_access_token_id: @token.id)
      return forget_failures if @subscription&.endpoint_digest == digest

      PushSubscription.where(personal_access_token_id: @token.id)
                      .or(PushSubscription.where(endpoint_digest: digest)).delete_all
      @subscription = PushSubscription.create!(user: current_user, personal_access_token: @token, endpoint: endpoint)
    end

    def forget_failures
      return if @subscription.failed_attempts.zero? && @subscription.first_failed_at.nil?

      @subscription.update_columns(failed_attempts: 0, first_failed_at: nil, updated_at: Time.current)
    end

    # Transaction advisory locks on the token and on the address, in one sorted
    # order, so two saves that share either wait instead of tripping a unique
    # index. Uncached: the SELECT has to run even if this connection asked the
    # same before.
    def lock(digest)
      keys = ["push_subscription:token:#{@token.id}", "push_subscription:endpoint:#{digest}"]
      PushSubscription.uncached do
        PushSubscription.connection.select_all(
          'SELECT 1 FROM (SELECT unnest($1::text[]) AS key ORDER BY key) locks ' \
          'CROSS JOIN LATERAL pg_advisory_xact_lock(hashtextextended(locks.key, 0))',
          'Push subscription locks', ["{#{keys.join(',')}}"]
        )
      end
    end
  end
end
