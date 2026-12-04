# frozen_string_literal: true

module Organisations
  # The door behind the translate button of a field somebody writes to others in
  # (a message; later a comment and a ticket). The page sends what stands in the
  # field and a target language, and gets the same text in that language back as
  # JSON, to put into the field. Nothing is stored and no record is read: the
  # text is the caller's own, so the only questions are the base controller's
  # (an active member of this organisation) and the registry's (can this
  # organisation's AI translate).
  #
  # The rule, the cap and the provider call are Translations::Draft's. This
  # controller words the answer: a status and one sentence the page shows.
  class TranslationsController < BaseController
    # The status of a refusal. The page shows the sentence whatever the status;
    # the status says whose turn it is: the writer's (422), an admin's (403), the
    # month's (429) or nobody's (503, try again).
    STATUSES = {
      blank: :unprocessable_content,
      too_long: :unprocessable_content,
      invalid_text: :unprocessable_content,
      unknown_language: :unprocessable_content,
      unavailable: :forbidden,
      quota_exceeded: :too_many_requests,
      failed: :service_unavailable
    }.freeze

    def create
      authorize current_organisation, :create?, policy_class: TranslationPolicy

      result = ::Translations::Draft.call(organisation: current_organisation, user: current_user,
                                          text: params[:text], target: params[:target])
      return render json: { text: result.text } if result.ok?

      render json: { error: refusal_text(result), code: result.status }, status: STATUSES.fetch(result.status)
    end

    private

    # :unavailable and :quota_exceeded say what every AI surface says about them
    # (one source each, shared.ai); the rest is this door's own.
    def refusal_text(result)
      case result.status
      when :unavailable
        ::Lalabase::Llm::FeatureRegistry.unavailable_hint(result.availability, current_organisation)
      when :quota_exceeded
        t('shared.ai.quota_exhausted_member_hint')
      when :too_long
        t('services.translations.too_long', max: helpers.number_with_delimiter(::Translations::Draft::MAX_CHARS))
      else
        t("services.translations.#{result.status}")
      end
    end
  end
end
