# frozen_string_literal: true

module Overview
  # Three fixed questions to the assistant (plan of the overview 5.8, decision D2), under the
  # sentence of the overview and in the empty state of the assistant's lane. Each is a text
  # action (F4): a click opens the lane and asks the question as the first message of a new
  # thread, unless a draft stands in the lane's field; then it only opens the lane
  # (assistant_trigger#ask -> assistant_panel#askQuestion, lib/assistant_starter.js). The
  # lane never opens by itself, and nothing reaches a provider without the click.
  #
  # Rendered only where the person may use the assistant (ApplicationController#
  # assistant_available?) and chat has an AI route in the organisation; elsewhere nothing,
  # not a control that cannot work. The questions only read: the assistant writes nothing.
  #
  # Only where the lane exists (from lg on, the lane's own breakpoint): below it the click
  # would reach nothing, so the questions are left out there (rule 7, the assistant has its
  # own way in on a phone).
  class StarterQuestionsComponent < ViewComponent::Base
    QUESTION_KEYS = %w[since_yesterday start_today my_week].freeze
    LAYOUTS = { row: 'flex flex-wrap gap-x-5 gap-y-1', stack: 'flex flex-col items-start gap-2' }.freeze

    def initialize(organisation:, layout: :row, classes: nil)
      super()
      @organisation = organisation
      @layout = LAYOUTS.fetch(layout)
      @classes = classes
    end

    def render?
      helpers.assistant_available? && organisation.ai_available_for?(:chat)&.available?
    end

    def call
      tag.nav(class: ['hidden lg:block', @classes], aria: { label: t('overview.starter_questions.label') },
              data: { starter_questions: true }) do
        tag.ul(safe_join(QUESTION_KEYS.map { |key| tag.li(question_button(t("overview.starter_questions.#{key}"))) }),
               class: @layout)
      end
    end

    private

    attr_reader :organisation

    def question_button(question)
      tag.button(question, type: 'button',
                           class: 'text-sm font-medium text-body underline underline-offset-2 hover:text-heading ' \
                                  'focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ink rounded',
                           data: { controller: 'assistant-trigger', action: 'assistant-trigger#ask',
                                   assistant_trigger_question_value: question })
    end
  end
end
