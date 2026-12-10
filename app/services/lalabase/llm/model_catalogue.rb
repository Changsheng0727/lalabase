# frozen_string_literal: true

# The chat models an organisation can choose for its OWN access: what the model
# choice of "Eigene Konfiguration" offers, and the model a chat runs on when none is
# chosen.
#
# It reads the access the organisation stores (Factory.own_chat_probe), never the one
# that routes its chat today: while a package governs, the page still edits the own
# access, and the models to choose from are those of the stored key.
#
# Four answers (STATES):
#
#   :none         no own access is stored, so there is nothing to choose for.
#   :listed       the provider named its models (or has a fixed list, Google).
#   :unavailable  a provider that has a list did not answer just now. The page then
#                 offers the default and the stored model, and says so.
#   :free_text    an endpoint of the customer's own that lists nothing: the model is
#                 typed, as it always was for that provider.
#
# The list is kept for an hour (Rails.cache), a failure for a minute, so a settings
# page does not ask the provider at every visit and a provider that is down is not
# asked by every reload. The key names the access by a keyed digest: another key or
# endpoint is another entry, and the token itself is in no cache key.
#
# It decides nothing: a chosen model is not checked against it on save. The key is the
# organisation's own, and a model its provider refuses is what "Speichern und prüfen"
# reports (Lalabase::Llm::ConnectionCheck asks the chosen model for an answer).
module Lalabase
  module Llm
    class ModelCatalogue
      STATES = %i[none listed unavailable free_text].freeze

      CACHE_TTL = 1.hour
      FAILURE_TTL = 1.minute
      CACHE_VERSION = 1

      # `models` in the order the provider gave them; `default` is the model a chat
      # runs on while none is chosen (nil where the provider has none); `chosen` is
      # the stored choice, nil for the default.
      Result = Struct.new(:state, :models, :default, :chosen, keyword_init: true) do
        def listed?
          state == :listed
        end

        def unavailable?
          state == :unavailable
        end

        def free_text?
          state == :free_text
        end

        def none?
          state == :none
        end

        # The stored choice when the list does not name it: a model that was retired,
        # one typed for an endpoint, or any choice while the list is unavailable. The
        # page keeps it selectable, so a save of the form never changes it unasked.
        def chosen_outside_list
          return nil if chosen.blank? || models.any? { |model| model.id == chosen }

          chosen
        end
      end

      def self.call(**kwargs)
        new(**kwargs).call
      end

      def initialize(organisation:)
        @organisation = organisation
      end

      def call
        provider = ::Lalabase::Llm::Factory.own_chat_probe(@organisation)
        return result(:none, []) if provider.nil?

        models = cached_models(provider) || []
        result(models.empty? ? empty_state(provider) : :listed, models, provider: provider)
      end

      private

      # A provider without a model of its own to fall back on is an endpoint whose
      # names nobody here knows: its model is typed.
      def empty_state(provider)
        provider.class.fallback_chat_model.present? ? :unavailable : :free_text
      end

      def result(state, models, provider: nil)
        Result.new(state: state, models: models, default: default_model(provider, models),
                   chosen: (@organisation.preferred_chat_model.presence if provider))
      end

      # The provider's fallback, under the name its list gives it.
      def default_model(provider, models)
        id = provider&.class&.fallback_chat_model
        return nil if id.blank?

        models.find { |model| model.id == id } || Provider::ChatModel.new(id: id, label: id)
      end

      # @return [Array<Provider::ChatModel>, nil] nil when the provider could not be asked
      def cached_models(provider)
        key = cache_key(provider)
        cached = Rails.cache.read(key)
        return revive(cached) unless cached.nil?

        models = fetch_models(provider)
        Rails.cache.write(key, models ? models.map { |model| [model.id, model.label] } : false,
                          expires_in: models ? CACHE_TTL : FAILURE_TTL)
        models
      end

      # Plain pairs go into the cache, never a Struct: an entry outlives a deploy.
      def revive(cached)
        return nil unless cached.is_a?(Array)

        cached.map { |id, label| Provider::ChatModel.new(id: id, label: label) }
      end

      # Breadth on purpose, as in ConnectionCheck: a hand-typed endpoint and a
      # malformed key fail in ways no provider maps, and a settings page must still be
      # drawn. The class goes to the log, the page says only that the list is missing.
      def fetch_models(provider)
        Array(provider.chat_models).select { |model| model.id.present? }.uniq(&:id)
      rescue StandardError => e
        Rails.logger.warn("[ModelCatalogue] organisation #{@organisation.id}: #{e.class}")
        nil
      end

      def cache_key(provider)
        access = [@organisation.ai_access_token, @organisation.ai_api_base, @organisation.ai_organization_id].join("\0")
        digest = OpenSSL::HMAC.hexdigest('SHA256', Rails.application.secret_key_base, access)
        "ai_model_catalogue/v#{CACHE_VERSION}/#{@organisation.id}/#{provider.class.provider_name}/#{digest.first(32)}"
      end
    end
  end
end
