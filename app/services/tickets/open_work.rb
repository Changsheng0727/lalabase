# frozen_string_literal: true

# The one owner of "open tickets a person may read" in one organisation, and of "open tickets
# assigned to them". The cockpit above the organisations, the overview widget "my open tickets"
# and the key figures of the overview ask here; until 2026-12-07 each wrote the scope out by
# hand, and two said in a comment that they mirrored the third.
#
# OPEN is active work: a ticket whose status is neither done (is_completed, is_closed) nor parked
# (is_backlog). A ticket without a status, or in a project without such a value, is open.
# Judged by each ticket's OWN project (TicketAttributeDefinition.status_values_by_project_with_functions):
# the same status name may mean done in one project and open in another. Until 2026-12-07 the
# three readers pooled the values of every project, and "erledigt" done in project A hid the
# open "erledigt" tickets of project B.
#
# READABLE is TicketPolicy::Scope in the given projects. The project set is the caller's: the
# overview reads the active projects of ProjectPolicy::Scope (the default), the cockpit hands in
# the set it resolved for its unread count (Notification.source_projects_for), so it costs no
# second resolution. An empty set reads nothing, never the whole organisation.
#
# Both readers are relations without order or limit: each caller layers its own on top.
#
# Entry point: open, assigned
module Tickets
  class OpenWork
    INACTIVE_SYSTEM_FUNCTIONS = (TicketAttributeDefinition::CLOSED_SYSTEM_FUNCTIONS +
                                 TicketAttributeDefinition::BACKLOG_SYSTEM_FUNCTIONS).freeze

    def initialize(user:, organisation:, project_ids: nil)
      @user = user
      @organisation = organisation
      @project_ids = project_ids
    end

    # Open tickets the user may read in the projects.
    def open
      @open ||= if project_ids.empty?
                  Ticket.none
                else
                  TicketPolicy::Scope.new(user, Ticket.where(project_id: project_ids)).resolve.and(open_in_own_project)
                end
    end

    # Open tickets the user may read and is assigned to.
    def assigned
      open.assigned_to(user)
    end

    def project_ids
      @project_ids ||= ProjectPolicy::Scope.new(user, organisation.projects.active).resolve.pluck(:id)
    end

    private

    attr_reader :user, :organisation

    # One term per set of inactive values, ORed: (project in P1 and status not in V1) or (project
    # in P2 and status not in V2) ... Projects that agree on their values share a term, so the
    # statement grows with the number of distinct status setups, not with the number of projects.
    # A project without an inactive value has the empty set, whose term keeps every status.
    def open_in_own_project
      inactive = TicketAttributeDefinition.status_values_by_project_with_functions(project_ids, INACTIVE_SYSTEM_FUNCTIONS)
      project_ids.group_by { |id| inactive.fetch(id, []).sort }
                 .map { |values, ids| Ticket.where(project_id: ids).excluding_status_values(values) }
                 .reduce(:or)
    end
  end
end
