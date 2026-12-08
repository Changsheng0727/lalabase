# frozen_string_literal: true

module Overview
  # Overview widget "Nachfassen" (plan of the overview, 5.5): tickets the viewer follows (a ticket
  # they create they follow by default), that lie with somebody else and that nobody touched for
  # some days
  # (Overview::FollowUp decides the list). A row names the ticket, who has it, the project and
  # for how many days it was silent, and leads to the ticket. Nothing to follow up: one quiet
  # line, which is what a person who works alone always sees.
  #
  # A list cut by the limit says how many more there are, in words; no list shows exactly these
  # tickets, so the number is no link.
  #
  # Gated on tickets:read in any project, like "my open tickets".
  class FollowUpComponent < ViewComponent::Base
    def initialize(organisation:, user:, briefing:, limit: nil)
      super()
      @organisation = organisation
      @user = user
      @briefing = briefing
      @limit = limit
    end

    def should_render?
      Current.area_access_anywhere?(user, organisation, :tickets, :read)
    end

    private

    attr_reader :organisation, :user, :briefing

    delegate :rows, :silent_days, to: :follow_up

    def follow_up
      @follow_up ||= Overview::FollowUp.new(
        user: user, open_work: briefing.open_work, now: briefing.now,
        limit: Dashboards::LayoutEngine.effective_item_limit('limit' => @limit)
      )
    end

    def more_count
      follow_up.total - rows.size
    end

    # Who has the ticket, in the viewer's spelling of names.
    def assignee_names(ticket)
      helpers.viewer_ordered_users(ticket.assignees).map { |person| helpers.viewer_display_name(person) }.to_sentence
    end
  end
end
