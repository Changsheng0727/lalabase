# frozen_string_literal: true

module Neo
  module Translate
    # Whose AI translates: the part of the translate button that belongs to the
    # ORGANISATION. Invisible; neo_translate_controller.js reads it.
    #
    # * which organisation it is (the button asks the source of the organisation
    #   the form writes in and no other: in the form that starts a conversation
    #   above the organisations the part of the organisation chosen before still
    #   stands in the form while the new one loads);
    # * the address of the organisation's translation door;
    # * whether its AI can translate (the registry row the door asks as well);
    # * if it can: the line that names the provider the text is sent to. A draft
    #   of a message reaches a provider through this button only, so the button
    #   says to whom before the click;
    # * if it cannot: the notice the button opens instead. It says what the
    #   button is, that it needs the AI of the organisation, why that AI cannot
    #   translate (the one sentence every AI surface says, through
    #   Neo::Ai::UnavailableHintComponent) and, for somebody who may open the AI
    #   area, the way there. Nobody else gets the link: it would answer "not
    #   allowed".
    #
    # Rendered inside the form the button stands in. In the form that starts a
    # conversation it stands in the frame of the organisation's fields, so it
    # follows the organisation chosen above the organisations.
    class SourceComponent < ViewComponent::Base
      FEATURE = :draft_translation

      def initialize(organisation:, user:)
        super()
        @organisation = organisation
        @user = user
      end

      attr_reader :organisation

      def availability
        @availability ||= organisation.ai_available_for?(FEATURE)
      end

      delegate :available?, to: :availability

      def source_data
        { neo_translate_target: 'source', organisation: organisation.id,
          url: helpers.organisation_translations_path(organisation),
          available: available?.to_s, recipient: recipient }
      end

      # The provider of the rung this feature routes on (a utility feature: the
      # cheapest one), named as the AI settings name it.
      def recipient
        return nil unless available?

        label = ::Lalabase::Llm::Factory.chat_recipient_label(organisation, utility: feature.utility?)
        t('components.translate.recipient', provider: label)
      end

      # The policy reads the organisation from the tenant, and above the
      # organisations there is none: asked under the organisation the notice is for.
      def ai_area_reachable?
        ActsAsTenant.with_tenant(organisation) { AiOverviewPolicy.new(@user, organisation).show? }
      end

      private

      def feature
        ::Lalabase::Llm::FeatureRegistry.fetch(FEATURE)
      end
    end
  end
end
