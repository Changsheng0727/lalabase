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
  # The rule, the cap and the provider call are Translations::Draft's. How the
  # answer is worded is TranslationAnswer's: a status and one sentence the page
  # shows.
  class TranslationsController < BaseController
    include TranslationAnswer

    def create
      authorize current_organisation, :create?, policy_class: TranslationPolicy

      render_translation ::Translations::Draft.call(organisation: current_organisation, user: current_user,
                                                    text: params[:text], target: params[:target])
    end
  end
end
