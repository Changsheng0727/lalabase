# frozen_string_literal: true

module Neo
  module Translate
    # The translate button of a field somebody writes to others in: ONE control
    # of two joined parts (owner, 2026-12-04). The left part translates and
    # says into which language by its code (EN, NL: two letters whatever the
    # language, a written name made the control as wide as its longest
    # language). The right part, a gear, opens the settings: today the list of
    # languages. Markup only; neo_translate_controller.js on the form does the
    # work (the controller's head comment says what and why).
    #
    # The left part carries no word, so its name is its label and its tooltip
    # ("Translate into English"), filled again in the page when a language is
    # chosen.
    #
    # The button is always there (owner, 2026-12-04), also where the AI of the
    # organisation cannot translate: a click then opens the notice that says so
    # (Neo::Translate::SourceComponent holds it). So this part knows no
    # organisation, and one control serves the form above the organisations
    # whatever is chosen in it.
    #
    # Place it in the row under the field, and Neo::Translate::PanelComponent
    # under that row.
    class ControlComponent < ViewComponent::Base
      # The marker the button's name is filled at in the page, once a language
      # is chosen (neo_translate_controller#markLanguage).
      PLACEHOLDER = '{language}'

      # What both parts share so they read as one control: the part under the
      # pointer or with the focus lies on top, so its edge and its ring are
      # not cut by the neighbour that overlaps it by the one shared line.
      SEGMENT = 'relative hover:z-10 focus-visible:z-10'

      # @param user [User] decides the language the button starts with
      #   (Translations::Languages.default_for)
      def initialize(user:)
        super()
        @default = ::Translations::Languages.default_for(user)
      end

      attr_reader :default

      # [code, label in the reader's language], in the order of the list.
      def languages
        ::Translations::Languages.codes.map { |code| [code, ::Translations::Languages.label(code)] }
      end

      def default_label
        ::Translations::Languages.label(default)
      end

      def action_label(language)
        t('components.translate.action', language: language)
      end
    end
  end
end
