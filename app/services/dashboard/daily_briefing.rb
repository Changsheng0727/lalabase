# frozen_string_literal: true

# Aggregates the "what's new since the daily cutoff" briefing for a user
# within an organisation. Cutoff is today at 06:00 local; if it's currently
# before 06:00, the cutoff is yesterday at 06:00 (so early-morning users still
# see the previous day's activity). One instance per request, handed to every widget the
# request draws, so the figures two widgets share are read once.
#
# Entry point: greeting_phrase, today, open_work, last_visit, projects_overview, period_hours,
# new_activities_by_project, recent_activities_others, unread_notifications_count, last_active_project
module Dashboard
  class DailyBriefing
    DAILY_CUTOFF_HOUR = 6
    MAX_ACTIVITY_ITEMS_PER_PROJECT = 5

    attr_reader :user, :organisation, :now

    def initialize(user:, organisation:, now: Time.current)
      @user = user
      @organisation = organisation
      @now = now
    end

    def cutoff_time
      @cutoff_time ||= begin
        base = now.change(hour: DAILY_CUTOFF_HOUR, min: 0, sec: 0)
        now.hour < DAILY_CUTOFF_HOUR ? base - 1.day : base
      end
    end

    # By the clock of the person (User#time_zone), not of the server: the app runs in UTC, and
    # 19:30 in Berlin was "Hallo" there.
    def greeting_phrase
      hour = now.in_time_zone(user.time_zone).hour
      if hour < 11 then I18n.t('dashboard.briefing.greeting.morning')
      elsif hour < 18 then I18n.t('dashboard.briefing.greeting.afternoon')
      else
        I18n.t('dashboard.briefing.greeting.evening')
      end
    end

    # One Overview::Today per request: the widget "Heute" and the sentence above the rows read the
    # same instance, so they share its queries and cannot tell two numbers. The widget's limit
    # cuts its rows (Overview::Today#groups), not the instance.
    def today
      @today ||= Overview::Today.new(organisation: organisation, user: user)
    end

    # The open tickets the viewer may read in the projects of the overview (Tickets::OpenWork), one
    # per request for the widgets that build on them.
    def open_work
      @open_work ||= Tickets::OpenWork.new(user: user, organisation: organisation, project_ids: project_ids)
    end

    # From when "Seit dem letzten Besuch" counts (Overview::LastVisit). One per request: the page
    # notes the visit on it before the widget reads the moment.
    def last_visit
      @last_visit ||= Overview::LastVisit.new(user: user, organisation: organisation, fallback: cutoff_time, now: now)
    end

    def project_ids
      @project_ids ||= permitted_projects.pluck(:id)
    end

    def permitted_projects
      @permitted_projects ||= ProjectPolicy::Scope.new(user, organisation.projects.active).resolve
    end

    # Activities grouped by project. Each entry is a Hash:
    #   { project:, items: [Activity, ...] }
    # Empty if there's nothing new.
    def new_activities_by_project
      return [] if project_ids.empty?

      activities = Activity
                   .where('activities.created_at >= ?', cutoff_time)
                   .where.not(actor_id: user.id) # only "what others did"
                   .joins("LEFT JOIN tickets ON activities.trackable_type = 'Ticket' AND tickets.id = activities.trackable_id")
                   .where('tickets.project_id IN (?) OR activities.trackable_type != ?', project_ids, 'Ticket')
                   .includes(:actor, :trackable)
                   .order(created_at: :desc)
                   .limit(100)

      grouped = activities.group_by { |a| project_for_activity(a) }.compact
      grouped
        .reject { |project, _| project.nil? || !project_ids.include?(project.id) }
        .sort_by { |_, items| -items.first.created_at.to_i }
        .map { |project, items| { project: project, items: items.first(MAX_ACTIVITY_ITEMS_PER_PROJECT) } }
    end

    def new_activities_count
      new_activities_by_project.sum { |group| group[:items].size }
    end

    # Hours tracked by current_user for the given reporting period (the canonical
    # set lives in Overview::TimePeriod). "unbilled" = sessions not yet billed
    # (billed=false). Memoised per period so a page with both week widgets on the
    # same period runs the aggregation once.
    #
    # @param period_key [String] one of Overview::TimePeriod::KEYS (unknown -> DEFAULT)
    # @return [Hash] period_key, title_key, subtitle, tracked, unbilled,
    #   buckets (Array<Hash{label:, hours:, date:, current:}> for the chart)
    def period_hours(period_key = Overview::TimePeriod::DEFAULT)
      @period_hours ||= {}
      @period_hours[Overview::TimePeriod.normalize(period_key)] ||= compute_period_hours(period_key)
    end

    # The average of the viewer's own hours over the `weeks` full weeks before this one (the same
    # window rule as period_hours: the app's clock, a week from Monday). For the time widget of the
    # overview (Overview::TimeAndBillingComponent): a week is read against the person's own usual.
    def weekly_average_hours(weeks: 4)
      @weekly_average_hours ||= {}
      @weekly_average_hours[weeks] ||= begin
        this_week = now.beginning_of_week
        minutes = own_time_sessions.where(occurred_on: (this_week - weeks.weeks)...this_week).sum(:duration)
        (minutes / 60.0 / weeks).round(1)
      end
    end

    # On how many of the `count` weekdays (Monday to Friday) before today the viewer booked time.
    # One query. The overview draws the bars of the week only for somebody who books regularly: the
    # application knows no holidays and no part-time, so for anybody else a day "without an entry"
    # would be noise.
    def booked_weekdays_count(count:)
      @booked_weekdays_count ||= {}
      @booked_weekdays_count[count] ||= begin
        days = weekdays_before(now.to_date, count)
        booked = own_time_sessions.where(occurred_on: days.last.beginning_of_day..days.first.end_of_day)
                                  .distinct.pluck(Arel.sql('CAST(occurred_on AS date)'))
        (booked & days).size
      end
    end

    # The number at "Mitteilungen" in the navigation (Notifications::UnreadSplit:
    # channel_in_app + access, and without the messages where they have a place
    # of their own in this organisation). The tile links to the inbox, whose list
    # shows exactly these rows.
    def unread_notifications_count
      @unread_notifications_count ||= Notifications::UnreadSplit.call(user: user, organisation: organisation).notifications_count
    end

    # Aggregated feed: one entry per (Trackable, Actor) with a headline action
    # and a secondary counter. Reduces noise from multiple edits of the same
    # ticket by the same person.
    #
    # Orthogonal to the notifications lane: Activities on Trackables for which
    # the user already has a notification are hidden. The lane thus shows only
    # "What is happening in your projects without the system having directly
    # informed you?" — no duplicate of the notifications lane.
    # @return [Array<BriefingActivityGroup>]
    def recent_activities_others(limit: 20)
      return [] if project_ids.empty?

      notified_trackables = user.notifications
                                .where(organisation: organisation)
                                .pluck(:notifiable_type, :notifiable_id)
                                .to_set

      raw = Activity
            .where.not(actor_id: user.id)
            .joins("LEFT JOIN tickets ON activities.trackable_type = 'Ticket' AND tickets.id = activities.trackable_id")
            .where('tickets.project_id IN (?) OR activities.trackable_type != ?', project_ids, 'Ticket')
            .includes(:actor, :trackable)
            .order(created_at: :desc)
            .limit(limit * 3) # load more so that enough groups remain after aggregation + notification filter
            .to_a
            .reject do |a|
        pid = project_id_for_activity(a)
        pid.nil? || !project_ids.include?(pid)
      end
            .reject { |a| notified_trackables.include?([a.trackable_type, a.trackable_id]) }

      BriefingActivityGroup.aggregate(raw).first(limit)
    end

    # One row per project the viewer may open (active, ProjectPolicy::Scope), for the project table
    # of the overview (Overview::ProjectsTableComponent):
    #
    #   open_count     open tickets the viewer may read, open by the project's OWN status values
    #                  (Tickets::OpenWork: neither done nor backlog)
    #   overdue_count  of those, the ones due before today
    #   unbilled_hours hours not billed yet, in billing or not (TimeSessionPolicy::Scope)
    #   unread_count   unread rows of the inbox rule (areas, active projects); the table shows no
    #                  column for it any more, "with entries" still counts it
    #   last_activity_at the last change of a ticket the viewer may read
    #   open_moved_at  the last change of one of its open tickets (the rule of the stale mark: a
    #                  done ticket edited yesterday does not make the open ones move)
    #
    # Each figure is one grouped query for all projects. Sorted by overdue tickets, then by name.
    def projects_overview
      return [] if project_ids.empty?

      unread = Notification.inbox_unread(user, organisation)
                           .where(project_id: project_ids)
                           .group(:project_id)
                           .count

      open_tickets = Tickets::OpenWork.new(user: user, organisation: organisation, project_ids: project_ids).open
      open_stats = open_tickets.group(:project_id).pluck(:project_id, Arel.sql('COUNT(*)'), Ticket.arel_table[:updated_at].maximum)
                               .to_h { |id, count, moved_at| [id, [count, moved_at]] }
      overdue_counts = open_tickets.due_in_past.group(:project_id).count

      unbilled = TimeSessionPolicy::Scope.new(
        user, TimeSession.where(project_id: project_ids, organisation: organisation)
      ).resolve.where(billed: false).group(:project_id).sum(:duration)

      last_activity = TicketPolicy::Scope.new(user, Ticket.where(project_id: project_ids))
                                         .resolve.group(:project_id).maximum(:updated_at)

      permitted_projects.map do |project|
        open_count, open_moved_at = open_stats[project.id]
        {
          project: project,
          open_count: open_count || 0,
          overdue_count: overdue_counts[project.id] || 0,
          unbilled_hours: ((unbilled[project.id] || 0) / 60.0).round(1),
          unread_count: unread[project.id] || 0,
          last_activity_at: last_activity[project.id],
          open_moved_at: open_moved_at
        }
      end.sort_by { |e| [-e[:overdue_count], e[:project].name.to_s.downcase] }
    end

    # Most recently touched project the user has access to. Used for the
    # "back to my last project" quick action.
    def last_active_project
      @last_active_project ||= permitted_projects
                               .joins(:tickets)
                               .where('tickets.updated_at >= ?', 30.days.ago)
                               .order('tickets.updated_at DESC')
                               .first
    end

    private

    def compute_period_hours(period_key)
      period = Overview::TimePeriod.range_for(period_key, now: now)
      sessions = own_time_sessions.where(occurred_on: period.start_at..period.end_at)
      tracked_minutes  = sessions.sum(:duration)
      unbilled_minutes = sessions.where(billed: false).sum(:duration)

      {
        period_key: period.key,
        title_key: period.title_key,
        subtitle: period.subtitle,
        tracked: (tracked_minutes / 60.0).round(1),
        unbilled: (unbilled_minutes / 60.0).round(1),
        buckets: build_period_buckets(period, sessions)
      }
    end

    # The viewer's own bookings in this organisation: every hours figure "of mine" reads these.
    def own_time_sessions
      TimeSession.where(creator: user, organisation: organisation)
    end

    # The `count` weekdays (Monday to Friday) before `date`, newest first.
    def weekdays_before(date, count)
      days = []
      day = date
      while days.size < count
        day -= 1
        days << day unless day.saturday? || day.sunday?
      end
      days
    end

    # Time-series buckets for the chart: monthly for the quarter (3 bars),
    # daily for the shorter periods. Each bucket: { label:, hours:, date:, current: }.
    # Aggregated in Ruby from the already-scoped per-user/per-period set (bounded,
    # so no extra query), using occurred_on.to_date for zone-consistent bucketing.
    def build_period_buckets(period, sessions)
      by_day = sessions.group_by { |s| s.occurred_on.to_date }
                       .transform_values { |arr| arr.sum(&:duration) / 60.0 }
      today = now.to_date

      if period.key == 'this_quarter'
        first_month = period.start_at.to_date.beginning_of_month
        (0..2).map do |i|
          month_start = first_month + i.months
          month_end   = month_start.end_of_month
          hours = by_day.select { |d, _| d >= month_start && d <= month_end }.values.sum
          { label: I18n.l(month_start, format: '%b'), hours: hours.round(1), date: month_start,
            current: today >= month_start && today <= month_end }
        end
      else
        (period.start_at.to_date..period.end_at.to_date).map do |date|
          { label: day_bucket_label(date, period.key),
            hours: (by_day[date] || 0.0).round(1),
            date: date,
            current: date == today }
        end
      end
    end

    # Weekday abbreviation for the week view (Sunday-first array indexed by wday),
    # plain day-of-month number for the longer daily views.
    def day_bucket_label(date, period_key)
      period_key == 'this_week' ? I18n.t('date.abbr_day_names')[date.wday] : date.day.to_s
    end

    def project_for_activity(activity)
      case activity.trackable
      when Ticket then activity.trackable.project
      when Note, Document, TimeSession then activity.trackable.project
      end
    end

    # FK-only variant without loading the project — avoids N+1 in the reject block.
    def project_id_for_activity(activity)
      case activity.trackable
      when Ticket, Note, Document, TimeSession then activity.trackable.project_id
      end
    end
  end
end
