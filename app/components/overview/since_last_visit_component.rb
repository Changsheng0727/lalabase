# frozen_string_literal: true

module Overview
  # Overview widget "Seit dem letzten Besuch" (plan of the overview, 5.6): what others did since
  # the viewer last looked, per project and as counts, not as a feed of events
  # (Overview::SinceLastVisit counts, Overview::LastVisit decides from when). The header names the
  # moment it counts from. A row names a project and what is new in it, and leads to the
  # project's activities, where the events themselves stand.
  #
  # Always renders: a kind is counted only where the viewer reads its area, and a viewer who reads
  # none gets the quiet line.
  class SinceLastVisitComponent < ViewComponent::Base
    def initialize(organisation:, user:, briefing:, limit: nil)
      super()
      @organisation = organisation
      @user = user
      @briefing = briefing
      @limit = limit
    end

    def should_render?
      true
    end

    private

    attr_reader :organisation, :user, :briefing

    def since
      briefing.last_visit.since
    end

    # In the viewer's own zone, like the greeting above the rows.
    def since_label
      l(since.in_time_zone(user.time_zone), format: :short)
    end

    def news
      @news ||= Overview::SinceLastVisit.new(user: user, organisation: organisation, since: since,
                                             projects: briefing.permitted_projects)
    end

    def rows
      @rows ||= news.rows.first(Dashboards::LayoutEngine.effective_item_limit('limit' => @limit))
    end

    def more_count
      news.rows.size - rows.size
    end

    # "3 neue Tickets · 1 erledigt · 2 Kommentare", each count in its own element.
    def counts_line(row)
      safe_join(row.counts.map { |kind, count| tag.span(t("overview.since_last_visit.#{kind}", count: count), data: { kind: kind }) }, ' · ')
    end
  end
end
