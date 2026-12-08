# frozen_string_literal: true

module Overview
  # Overview widget "Zuletzt bearbeitet" (plan of the overview, 5.7): the tickets, notes,
  # documents and meetings the viewer last worked on themselves, newest first, each once
  # (Overview::RecentItems decides the list and looks every thing up through its policy scope).
  # A jump list back to one's own work: a row names the thing, its project and how long ago, and
  # leads to it. The kind icon is the one of the inbox rows (Inbox::RowKind).
  #
  # Always renders: it is the viewer's own work, and each kind is read through its own rule.
  class MyRecentItemsComponent < ViewComponent::Base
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

    def rows
      @rows ||= Overview::RecentItems.new(
        user: user, organisation: organisation, project_ids: briefing.project_ids,
        limit: Dashboards::LayoutEngine.effective_item_limit('limit' => @limit)
      ).rows
    end

    def icon(row)
      Inbox::RowKind::ICONS.fetch(row.record.class.name)
    end

    def title(row)
      row.record.title.presence || t('overview.my_recent_items.untitled')
    end

    def path(row)
      record = row.record
      case record
      when Ticket then helpers.organisation_project_ticket_path(organisation, record.project, record)
      when Note then helpers.organisation_project_note_path(organisation, record.project, record)
      when Document then helpers.organisation_project_document_path(organisation, record.project, record)
      when Meeting then helpers.organisation_project_meeting_path(organisation, record.project, record)
      end
    end
  end
end
