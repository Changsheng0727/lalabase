# frozen_string_literal: true

# The languages the translate button offers (Translations::Draft): the codes, the
# name the instructions give the model, and which one a click on the button
# itself takes. The name a person reads comes from the locale files
# (components.translate.languages); the list here is the one both read.
#
# Entry point: .codes, .known?, .english_name, .label, .default_for
module Translations
  module Languages
    # Code => the English name, as the instructions to the model spell it. The
    # order is the order of the menu.
    ENGLISH_NAMES = {
      'en' => 'English',
      'de' => 'German',
      'fr' => 'French',
      'es' => 'Spanish',
      'it' => 'Italian',
      'nl' => 'Dutch',
      'pl' => 'Polish'
    }.freeze
    DEFAULT = 'en'
    # For somebody whose interface is in DEFAULT: translating English into
    # English is a wasted click, and such a person writes to German readers here.
    DEFAULT_FOR_DEFAULT_READERS = 'de'
    LABEL_SCOPE = 'components.translate.languages'

    module_function

    def codes
      ENGLISH_NAMES.keys
    end

    def known?(code)
      code.is_a?(String) && ENGLISH_NAMES.key?(code)
    end

    def english_name(code)
      ENGLISH_NAMES.fetch(code)
    end

    # The name in the reader's language.
    def label(code)
      I18n.t("#{LABEL_SCOPE}.#{code}")
    end

    # The language a click on the button translates into, without the menu.
    def default_for(user)
      user&.language_preference == DEFAULT ? DEFAULT_FOR_DEFAULT_READERS : DEFAULT
    end
  end
end
