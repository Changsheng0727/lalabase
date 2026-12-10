# frozen_string_literal: true

# app/services/lalabase/llm/connection_check.rb
#
# "Does the access this organisation is configured with actually answer?" — the one
# question the AI area could ask but never remember (doc/ki_bereich_navigation_plan.md
# S7, decision E3, gaps L5/L6/L10).
#
# It exists as a service rather than as controller code because it now has TWO callers
# that must not disagree: the header button on "Zugang" and "Speichern und prüfen" on
# the own-configuration screen. Both have to run the same probe, judge it by the same
# rule and leave the same trace, and the version this replaces did none of that — it was
# eight lines of rescue chain inside Organisations::AiSettingsController, and its result
# lived exactly as long as one flash message.
#
# Three decisions carry the whole file:
#
#   * GATE-FREE (L6). Goes through Factory.chat_probe, not Factory.for_chat. The natural
#     order is "configure first, switch on afterwards", so the gated probe refused the
#     very organisation trying to set itself up, and an exhausted quota made it refuse
#     one whose access is perfectly fine. Neither answer is about the connection. The
#     rationale for why that is safe is stated once, at Factory#chat_probe.
#   * THE OUTCOME IS PERSISTED, THE PROVIDER'S WORDS ARE NOT (L10). Two columns,
#     ai_connection_checked_at and ai_connection_status, hold "when" and "ok/failed" —
#     never the message. A provider error can carry the endpoint, a request id, and on a
#     misconfigured openai_compatible endpoint whatever a stranger's server chose to
#     write; storing it would put unreviewed third-party text into a column the hub card
#     renders. The reason is in the log.
#     The flash may say more (`reason`, `detail`), but only about the organisation's
#     OWN access (Factory.own_chat_access?) at an endpoint nobody typed: the fixed
#     address of Anthropic, OpenAI or Google. Its failure tells nothing about a
#     network, and "this key is not scoped to a workspace" is the one sentence the
#     admin needs. An endpoint the customer typed keeps the fixed text: its failure
#     would say which ports it reaches. So does an operator's access (a package rung,
#     a system credential): its words are the operator's (an endpoint of its own
#     network, its account's state), and the key they point at is not the admin's.
#   * IT ASKS FOR AN ANSWER (2026-12-10). Listing the models proves the key and the
#     address; it does not prove that the model takes a chat. Until then a request the
#     provider refused on every call (Anthropic's 400 for `temperature`) left this check
#     green. So a check that listed models goes on to one tiny chat with the configured
#     model (Provider#answer_check): a handful of tokens per click, booked nowhere, and
#     the clicks count per person (Rack::Attack `ai_connection_checks/user`). On an
#     operator's access those tokens are the operator's, so it asks there only while
#     the organisation may chat on that access anyway (opted in, quota left): then the
#     test spends nothing a chat could not. An organisation that may not (AI still off,
#     quota spent, a new one trying the operator's key) gets the models listed only,
#     and every account it opens would otherwise be a free channel to that key.
#   * A CHECK NEVER FAILS THE REQUEST. Every error becomes a result, because this is a
#     diagnostic: an admin pressing "prüfen" on a broken access must get a red answer,
#     not a 500.
module Lalabase
  module Llm
    class ConnectionCheck
      # The four answers, in the order they are decided. `:ok` is the only one that
      # stores AI_CONNECTION_OK — everything else is a failure of the access, including
      # :missing_credential, which is what an organisation on BYOK looks like the moment
      # its token is gone.
      #
      # :no_models is kept apart from :error although both are failures: it is the one
      # outcome where the request SUCCEEDED and the answer was empty, which points at a
      # key without model access rather than at a wrong key. Collapsing the two would
      # send the admin looking in the wrong place.
      OUTCOMES = %i[ok no_models missing_credential error].freeze

      # What a failure may say beyond "failed", by the class the provider raised. Only
      # these three, and only for the own access at an endpoint nobody typed (see the
      # header): a class alone says nothing about a network, and each sends the admin
      # somewhere else (the key, the plan's limits, the model or the account). :refused
      # alone carries the provider's own words (`detail`), because that is where the
      # reason is. An AuthTransportError is no verdict on the key and stays unnamed.
      REASONS = {
        ::Lalabase::Llm::Provider::AuthError => :key_rejected,
        ::Lalabase::Llm::Provider::RateLimitError => :rate_limited,
        ::Lalabase::Llm::Provider::RequestRefusedError => :refused
      }.freeze

      # The provider's words shown under :refused, cut so a page cannot be filled with
      # them. The flash escapes them; they are never stored.
      DETAIL_LIMIT = 300

      # `reason` and `detail` are nil unless the failure may be named (REASONS).
      Result = Struct.new(:outcome, :provider_name, :message, :reason, :detail, keyword_init: true) do
        def ok?
          outcome == :ok
        end
      end

      def self.call(**kwargs)
        new(**kwargs).call
      end

      def initialize(organisation:)
        @organisation = organisation
      end

      def call
        result = probe
        record(result.ok?)
        result
      end

      private

      def probe
        provider_name = ::Lalabase::Llm::Factory.chat_provider_name(@organisation)
        own_access = ::Lalabase::Llm::Factory.own_chat_access?(@organisation)
        provider = ::Lalabase::Llm::Factory.chat_probe(@organisation)
        # connectivity_check returns false rather than raising when the request went
        # through and came back empty — that is :no_models, a different diagnosis from
        # a refused request.
        return Result.new(outcome: :no_models, provider_name: provider_name) unless provider.connectivity_check

        provider.answer_check if own_access || may_chat_on?(provider)
        Result.new(outcome: :ok, provider_name: provider_name)
      rescue ::Lalabase::Llm::Factory::MissingCredentialError => e
        Result.new(outcome: :missing_credential, provider_name: provider_name, message: e.message)
      rescue StandardError => e
        # Breadth on purpose, same as AiCredentialConnectivity: the providers wrap their
        # transport errors, but a malformed service-account JSON still surfaces as a raw
        # parser error, and a hand-typed endpoint can fail in ways no provider maps.
        Rails.logger.error("[ConnectionCheck] organisation #{@organisation.id}: #{e.class}: #{e.message}")
        failure(e, provider_name: provider_name, provider: provider, own_access: own_access)
      end

      # No provider (it could not be built), an operator's access or an endpoint the
      # customer typed: the failure stays unnamed, whatever was raised.
      def failure(error, provider_name:, provider:, own_access:)
        reason = (REASONS.find { |klass, _| error.is_a?(klass) }&.last if nameable?(error, provider, own_access))
        detail = (error.message.to_s.squish.truncate(DETAIL_LIMIT) if reason == :refused)
        Result.new(outcome: :error, provider_name: provider_name, message: error.message, reason: reason,
                   detail: detail.presence)
      end

      # Would a chat of this organisation run on the operator's access now? The two
      # gates Factory.chat_probe leaves out (see the header), asked of the credential
      # the probe resolved.
      def may_chat_on?(provider)
        return false unless @organisation.ai_enabled?

        ::Lalabase::Llm::Gate.ensure_within_quota!(@organisation, credential: provider.billing_credential)
        true
      rescue ::Lalabase::Llm::QuotaExceededError
        false
      end

      def nameable?(error, provider, own_access)
        provider && own_access && !provider.customer_endpoint? &&
          !error.is_a?(::Lalabase::Llm::Provider::AuthTransportError)
      end

      # update_columns, for the same reason Organisations::AiSettingsController#activate
      # gives: this write touches only its own two columns and must not be blocked by an
      # unrelated validation failure elsewhere on the organisation. A diagnostic that
      # cannot record its result because some other column is out of shape would be
      # worse than useless — it would report green while the hub stayed silent.
      #
      # No audit row, deliberately. The protocol (E5/L13) records DECISIONS a person
      # made about the processing; a connection probe changes nothing and would bury
      # those decisions under noise generated by a button anyone may press repeatedly.
      def record(successful)
        @organisation.update_columns(
          ai_connection_status: successful ? Organisation::AI_CONNECTION_OK : Organisation::AI_CONNECTION_FAILED,
          ai_connection_checked_at: Time.current,
          updated_at: Time.current
        )
      end
    end
  end
end
