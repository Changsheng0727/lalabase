# frozen_string_literal: true

module Neo
  module Translate
    # What the translate button says, under the field: ONE line that holds what
    # is true now, and the place of the notice.
    #
    # The line has three states, one shown (neo_translate_controller.js):
    # * at rest, where a translation would be sent ("The text goes to ..."), from
    #   the organisation's Neo::Translate::SourceComponent;
    # * after a translation, "Translated into English." and the way back;
    # * a sentence while the request runs, or the reason it was refused.
    # One line, and it is there from the start: nothing a person just touched
    # moves when it changes. The reply field of a conversation stands at the
    # foot of the page, where every added line pushes the field up.
    #
    # The line also carries the page's own sentences for the controller, so the
    # script holds no text.
    #
    # Two root elements on purpose: the caller's row can seat the line beside
    # something of its own (the reply field's hint), and the notice takes the
    # whole width below.
    class PanelComponent < ViewComponent::Base
      # The marker the language is filled at (the same as the control's).
      PLACEHOLDER = ControlComponent::PLACEHOLDER

      def line_data
        {
          neo_translate_target: 'line',
          translated_template: t('components.translate.translated', language: PLACEHOLDER),
          busy_text: t('components.translate.busy'),
          missing_source_text: t('components.translate.missing_organisation'),
          empty_text: t('services.translations.blank'),
          failed_text: t('services.translations.failed'),
          throttled_text: t('services.translations.throttled')
        }
      end
    end
  end
end
