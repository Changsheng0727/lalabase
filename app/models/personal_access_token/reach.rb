# frozen_string_literal: true

class PersonalAccessToken
  # The reach of a Personal Access Token: which organisations it may see and,
  # per organisation, which projects (every project of the organisation, or only
  # the linked ones). ONE value object for the token's contract, built from the
  # two scope tables, so a token-wide read (the HTTP inbox endpoint, the MCP tool
  # list_notifications) applies the same rule as the per-project gate
  # (#accessible_project?) instead of stopping at the organisation, which is what
  # the inbox endpoint did before: a token linked to one project listed the rows
  # of every project of that organisation.
  #
  # Tenant-free on purpose, like #accessible_project?: it reads the token's own
  # scope tables, because it is consulted BEFORE any tenant is set (the join to
  # projects only fetches each linked project's organisation). Immutable once
  # built; #project? and #project_id? are pinned against #accessible_project? in
  # the model spec so the object and ID gates cannot drift.
  #
  # A read that covers a whole organisation (the people directory, the conversations)
  # needs more than the organisation in the reach: the token has to hold it with every
  # project. That question has one place as well, #every_project? for one organisation
  # and #organisation_ids_with_every_project for all of them, and a list of
  # organisations is narrowed to them in the statement
  # (Organisation.reached_with_every_project), not after it was loaded.
  class Reach
    # organisation_ids: every organisation of the reach, whatever it holds of it.
    # organisation_ids_with_every_project: those among them held with every project.
    attr_reader :organisation_ids, :organisation_ids_with_every_project

    # @param token [PersonalAccessToken]
    def self.from_token(token)
      scopes = token.organisation_scopes
      linked = Hash.new { |hash, org_id| hash[org_id] = [] }
      unless scopes.all?(&:all_projects?)
        ActsAsTenant.without_tenant do
          token.personal_access_token_projects.joins(:project)
               .pluck('projects.organisation_id', 'personal_access_token_projects.project_id')
               .each { |org_id, project_id| linked[org_id] << project_id }
        end
      end
      by_organisation = scopes.to_h do |scope|
        [scope.organisation_id, scope.all_projects? ? nil : linked[scope.organisation_id]]
      end
      new(project_ids_by_organisation: by_organisation)
    end

    # The reach of a signed-in person without a token: every organisation they
    # are an active member of, and no narrowing to projects. For the inbox above
    # the organisations (AllInboxesController), which reads through the same
    # query as the token inbox. What the person may see INSIDE each organisation
    # is not decided here: the reader asks that per organisation, as it does for
    # a token.
    #
    # @param user [User]
    def self.for_person(user)
      new(project_ids_by_organisation: user.active_organisations.pluck(:id).index_with { nil })
    end

    # @param project_ids_by_organisation [Hash{String => Array<String>, nil}]
    #   nil means every project of that organisation.
    def initialize(project_ids_by_organisation:)
      @by_organisation = project_ids_by_organisation.transform_values { |ids| ids&.dup&.freeze }.freeze
      @organisation_ids = @by_organisation.keys.freeze
      @organisation_ids_with_every_project = @organisation_ids.select { |id| every_project?(id) }.freeze
    end

    def organisation?(organisation_id)
      @by_organisation.key?(organisation_id)
    end

    # Whether the reach holds this organisation with every project: named in it, and
    # without a choice of projects. An organisation with a list of projects, an empty
    # list included, and one outside the reach are both no. The question of a read that
    # belongs to no project (the people directory, a conversation, the glossary forms
    # without a project): a grant for some projects opens the organisation's projects,
    # not the organisation.
    def every_project?(organisation_id)
      organisation?(organisation_id) && @by_organisation[organisation_id].nil?
    end

    # nil = every project of the organisation; an Array = only these. An
    # organisation outside the reach yields [] (nothing), never nil (everything).
    def project_ids_for(organisation_id)
      return [] unless organisation?(organisation_id)

      @by_organisation[organisation_id]
    end

    # The same answer as PersonalAccessToken#accessible_project?, without a query.
    def project?(project)
      return false if project.nil?

      project_id?(project.organisation_id, project.id)
    end

    # For callers that know the routing IDs before loading a project or tenant.
    def project_id?(organisation_id, project_id)
      ids = project_ids_for(organisation_id)
      ids.nil? || ids.include?(project_id)
    end
  end
end
