# frozen_string_literal: true

module Overview
  # Overview widget "Heute": what needs the viewer today, as one list in groups (Overview::Today
  # decides the groups and their rows). A group is drawn only when it holds a row; with none the
  # widget says so in one line. A number beside a group is how many it holds, not how many rows
  # the limit left.
  #
  # The ticket rows are the rows of "my open tickets" (overview/_my_open_tickets_bucket), so the
  # row markup lives in one place; a ticket that waits carries the hourglass of the ticket list.
  # An unread row names its event and who acted, never what a conversation says.
  #
  # Always renders: the unread rows need no area, and the ticket groups are empty without one.
  class TodayComponent < ViewComponent::Base
    def initialize(organisation:, user:, briefing:, limit: nil)
      super()
      @organisation = organisation
      @user = user
      # Part of the overview base_params contract: the briefing hands out the request's one
      # Overview::Today, which the sentence above the rows reads as well.
      @briefing = briefing
      @limit = limit
    end

    def groups
      today.groups(limit: limit)
    end

    def should_render?
      true
    end

    def before_render
      # One count of the waiting marks for every ticket row, not one per row.
      helpers.ticket_waiting_counts_cache.preload(today.tickets(limit: limit))
    end

    def ticket_group?(group)
      today.ticket_group?(group.key)
    end

    def group_label(group)
      t("overview.today.group_#{group.key}")
    end

    private

    attr_reader :organisation, :user

    def today
      @briefing.today
    end

    def limit
      Dashboards::LayoutEngine.effective_item_limit('limit' => @limit)
    end
  end
end
