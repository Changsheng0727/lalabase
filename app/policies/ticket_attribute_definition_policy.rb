# frozen_string_literal: true

# Policy for ticket attribute definitions (custom fields)
# Only organisation admins manage them
# The record is the Project, since attributes are project-scoped
class TicketAttributeDefinitionPolicy < ApplicationPolicy
  # Who READS the fields of a project: whoever reads its tickets, the rule of
  # TicketPolicy::Scope and on purpose the same call. A field is part of a ticket, and its
  # name, labels and options are the project's own words (a status "Kunde zahlt nicht", a
  # select of customer names): somebody who opens the project for its documents alone
  # reads none of them. The token surfaces read through here (the REST field list, the
  # status keys beside both ticket lists).
  #
  # No `scope.all` for an account admin: this table has no tenant of its own (it is
  # scoped through its project), so `all` would be every organisation's fields.
  class Scope < Scope
    def resolve
      scope.where(project_id: AccessCheck::ProjectAccessService.accessible_project_ids(
        user, organisation, action: :read, area: :tickets
      ))
    end
  end

  def manage?
    account_admin?
  end
end
