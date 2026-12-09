# frozen_string_literal: true

module Api
  module V1
    # The push subscription of the calling token (API 1.24.0): where its client
    # hears about new notifications, a Web Push address (RFC 8030) on a host of
    # LALABASE_PUSH_HOSTS. One per token, so there is no id to name, as at
    # DELETE /api/v1/app_session.
    #
    # * PUT saves it (Actors::SavePushSubscription): 200 with the subscription,
    #   also when it replaced an earlier one or nothing changed. The body names
    #   `endpoint` and nothing else is read: an unknown member (`keys`) is
    #   ignored, as every /api/v1 body ignores what it does not know.
    # * GET answers it, 404 without one.
    # * DELETE removes it, 200 also without one: a client that signs out need
    #   not know whether it had one. A single write, so it stays here.
    #
    # The answer names the host of the address and never the address: it names
    # the device. `encrypted` is false while the core sends no body.
    #
    # Refused: a read-only token (403 read_only, by the base before anything
    # here), push switched off on the instance (403 push_disabled, PUT only: a
    # client still reads and removes what it has) and an address the core does
    # not allow (422 invalid_input, Notifications::PushEndpoint).
    class PushSubscriptionsController < BaseController
      # The body is read as sent: a wrapped copy under the controller's name
      # would be a second place for the address.
      wrap_parameters false

      idempotent :update, :destroy

      def show
        authorize current_token, :show?, policy_class: PushSubscriptionPolicy
        subscription = PushSubscription.find_by(personal_access_token_id: current_token.id)
        return render_error(error: 'not_found', status: :not_found) unless subscription

        render json: { data: serialize(subscription) }
      end

      def update
        authorize current_token, :update?, policy_class: PushSubscriptionPolicy
        result = Actors::SavePushSubscription.call(current_user: current_user, token: current_token,
                                                   endpoint: params[:endpoint])
        return render json: { data: serialize(result.resource) } if result.success?

        render_refusal(result)
      end

      def destroy
        authorize current_token, :destroy?, policy_class: PushSubscriptionPolicy
        removed = PushSubscription.where(personal_access_token_id: current_token.id).delete_all

        render json: { data: { removed: removed.positive? } }
      end

      private

      def serialize(subscription)
        {
          endpoint_host: subscription.endpoint_host,
          encrypted: false,
          created_at: subscription.created_at.iso8601,
          last_delivered_at: subscription.last_delivered_at&.iso8601
        }
      end

      def render_refusal(result)
        case result.code
        when :push_disabled
          render_error(error: 'push_disabled', message: result.errors.first, status: :forbidden)
        when :invalid_endpoint
          render_error(error: 'invalid_input', code: 'invalid_input', message: result.errors.first,
                       status: :unprocessable_content)
        when :internal_error
          render_error(error: 'internal_error', status: :internal_server_error)
        else
          render_error(error: 'validation_failed', errors: result.errors, status: :unprocessable_content)
        end
      end
    end
  end
end
