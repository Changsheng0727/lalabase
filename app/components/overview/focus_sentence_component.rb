# frozen_string_literal: true

module Overview
  # The sentence under the page head of the overview (F53 of the Belegungstabelle, plan of the
  # overview 5.1): the greeting, then at most three parts, each only when it is above zero and
  # the viewer has its area:
  #
  #   overdue  my overdue open tickets, in red with the word (red means too late, and only that)
  #   unread   unread rows addressed to me, the number of the group in "Heute"
  #   hours    my hours this week, only with the time area
  #
  # With none of them: "Nichts drängt." and the number of my open tickets.
  #
  # Page chrome like the onboarding banner, not a widget: no registry entry, shown above every
  # layout. The numbers come from the request's one Overview::Today and the briefing's hours, the
  # objects the widgets read, so the sentence never tells another number than the rows below.
  # Plain text without links: the widgets below lead on.
  class FocusSentenceComponent < ViewComponent::Base
    HOURS_PERIOD = 'this_week'

    def initialize(briefing:)
      super()
      @briefing = briefing
    end

    def call
      tag.p(safe_join([greeting, body], ' '), class: 'text-sm text-body mb-6', data: { overview_sentence: true })
    end

    private

    attr_reader :briefing

    delegate :user, :organisation, to: :briefing

    def greeting
      "#{briefing.greeting_phrase}."
    end

    def body
      parts = [overdue_part, unread_part, hours_part].compact
      return calm if parts.empty?

      safe_join([helpers.to_sentence(parts), '.'])
    end

    def overdue_part
      count = today.overdue_count
      return if count.zero?

      tag.span(t('overview.sentence.overdue', count: count), class: 'text-red-700 font-medium')
    end

    def unread_part
      count = today.unread_count
      t('overview.sentence.unread', count: count) if count.positive?
    end

    def hours_part
      return unless Current.area_access_anywhere?(user, organisation, :time_sessions, :read)

      hours = briefing.period_hours(HOURS_PERIOD)[:tracked]
      return unless hours.positive?

      t('overview.sentence.hours', hours: helpers.number_with_precision(hours, precision: 1))
    end

    def calm
      "#{t('overview.sentence.calm')} #{t('overview.sentence.open_tickets', count: today.assigned_open_count)}"
    end

    def today
      briefing.today
    end
  end
end
