# frozen_string_literal: true

# How a translation is answered to the page that asked for it: the text as
# JSON, or a status and one sentence the page shows. ONE owner for both doors,
# the draft's (Organisations::TranslationsController) and the one of a message
# somebody else wrote (Organisations::ConversationPostTranslationsController):
# the page reads both answers with the same code (lib/translate_draft.js,
# readAnswer).
#
# The including controller answers `current_organisation`.
module TranslationAnswer
  extend ActiveSupport::Concern

  # The status of a refusal. The page shows the sentence whatever the status;
  # the status says whose turn it is: the asker's (422), an admin's (403), the
  # month's (429) or nobody's (503, try again). A stale recipient needs a fresh page (409).
  STATUSES = {
    blank: :unprocessable_content,
    too_long: :unprocessable_content,
    invalid_text: :unprocessable_content,
    unknown_language: :unprocessable_content,
    unavailable: :forbidden,
    recipient_changed: :conflict,
    quota_exceeded: :too_many_requests,
    failed: :service_unavailable
  }.freeze

  private

  # result: a Translations::Draft::Result.
  def render_translation(result, **metadata)
    return render json: { text: result.text, **metadata } if result.ok?

    render json: { error: translation_refusal_text(result), code: result.status }, status: STATUSES.fetch(result.status)
  end

  # :unavailable and :quota_exceeded say what every AI surface says about them
  # (one source each, shared.ai); the rest is the translation's own.
  def translation_refusal_text(result)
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
