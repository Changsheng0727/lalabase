# frozen_string_literal: true

# Overview widget "Zeit und Abrechnung" (plan of the overview, 5.3): two blocks, each named by whose
# hours it shows.
#
#   Meine Woche       my hours this week (DailyBriefing#period_hours, the figure of the sentence
#                     above the rows), the average of the four full weeks before, and one bar per
#                     weekday. A weekday before today without an entry is drawn as an outline and
#                     named so. The bars only for somebody who booked on MIN_BOOKED_WEEKDAYS of the
#                     last RECENT_WEEKDAYS weekdays: the application knows no holidays and no
#                     part-time, so for anybody else "no entry" is noise.
#   Nicht berechnet   the organisation's hours not billed yet that the viewer may see
#                     (Overview::PortfolioStats, both unbilled buckets), and the part of them older
#                     than UNBILLED_AGEING_DAYS days.
#
# Every number links to the time list that shows exactly those hours (PeriodWidget.own_hours_path,
# Overview::PortfolioLinks). Gated on time_sessions:read in any project, like the widgets it
# replaces in the default (my_week_stats, my_week_chart, billing_overview).
module Overview
  class TimeAndBillingComponent < ViewComponent::Base
    include PortfolioLinks

    WEEK_PERIOD = 'this_week'
    AVERAGE_WEEKS = 4
    RECENT_WEEKDAYS = 10
    MIN_BOOKED_WEEKDAYS = 3
    # Unbilled hours booked more than this many days ago count as "older".
    UNBILLED_AGEING_DAYS = 30

    def initialize(organisation:, user:, briefing:)
      super()
      @organisation = organisation
      @user = user
      @briefing = briefing
    end

    def should_render?
      Current.area_access_anywhere?(user, organisation, :time_sessions, :read)
    end

    private

    attr_reader :organisation, :user, :briefing

    def week
      @week ||= briefing.period_hours(WEEK_PERIOD)
    end

    def week_hours
      week[:tracked]
    end

    def average_hours
      briefing.weekly_average_hours(weeks: AVERAGE_WEEKS)
    end

    def week_path
      Overview::PeriodWidget.own_hours_path(helpers, organisation: organisation, user: user, period: WEEK_PERIOD)
    end

    def show_bars?
      briefing.booked_weekdays_count(count: RECENT_WEEKDAYS) >= MIN_BOOKED_WEEKDAYS
    end

    # Monday to Friday always; a Saturday or Sunday only when it holds hours. Each bar:
    #   state  :today, :booked, :missing (a weekday before today without an entry) or :ahead
    def bars
      @bars ||= week[:buckets].filter_map do |bucket|
        date = bucket[:date]
        next if (date.saturday? || date.sunday?) && bucket[:hours].zero?

        bucket.merge(state: bar_state(bucket))
      end
    end

    def bar_state(bucket)
      return :today if bucket[:current]
      return :booked if bucket[:hours].positive?
      return :ahead if bucket[:date] > briefing.now.to_date

      :missing
    end

    # Height of a booked bar as a share of the busiest day; a floor keeps a short day visible.
    def bar_height_percent(hours)
      busiest = bars.map { |bar| bar[:hours] }.max.to_f
      return 0 if busiest.zero?

      [(hours / busiest * 100).round, 8].max
    end

    def bar_title(bar)
      if bar[:state] == :missing
        t('overview.time_and_billing.no_entry_day', day: bar[:label])
      else
        t('overview.time_and_billing.day_hours', day: bar[:label], hours: hours(bar[:hours]))
      end
    end

    def stats
      @stats ||= Overview::PortfolioStats.new(organisation: organisation, user: user)
    end

    def unbilled_hours
      stats.unbilled_hours
    end

    def unbilled_path
      time_tracking_drilldown_path(UNBILLED_STATUS_KEYS)
    end

    # The last day that counts as older: booked on it or before, the hours waited more than
    # UNBILLED_AGEING_DAYS days.
    def ageing_through
      Date.current - (UNBILLED_AGEING_DAYS + 1)
    end

    def aged_unbilled_hours
      @aged_unbilled_hours ||= stats.unbilled_hours_through(ageing_through)
    end

    def aged_unbilled_path
      time_tracking_drilldown_path(UNBILLED_STATUS_KEYS, through: ageing_through)
    end

    def hours(value)
      helpers.number_with_precision(value, precision: 1)
    end
  end
end
