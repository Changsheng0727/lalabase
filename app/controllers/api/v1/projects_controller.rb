# frozen_string_literal: true

module Api
  module V1
    class ProjectsController < BaseController
      include ReadableProject

      UUID_TYPE = ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Uuid.new

      def index
        # The rows are policy-scoped inside PersonalAccessTokens::ReachListing, per
        # organisation (Pundit.policy_scope!); a policy_scope here would be a second copy
        # nothing reads.
        skip_policy_scope
        projects = PersonalAccessTokens::ReachListing.new(reach: current_token.reach)
                                                     .projects(viewer: current_user, organisation_ids: organisation_ids)

        render json: { data: projects }
      end

      # GET /api/v1/projects/:id/ticket_attribute_definitions
      # Returns the custom attributes defined in the project (in particular status values).
      #
      # Two questions, each with one owner. Who opens the project: the gate of every
      # project door (ReadableProject), one 404 for everybody else. Who reads the fields:
      # the policy scope, whoever reads the project's tickets; an empty list is its
      # answer, not a refusal, so nothing is left to authorize. Until 2026-12-03 this
      # asked ProjectPolicy#show? alone, which a reader of the documents passes, and a
      # role that reads every project even where a grant shuts its holder out.
      def ticket_attribute_definitions
        project = readable_project(params[:id])

        ActsAsTenant.with_tenant(project.organisation) do
          skip_authorization
          defs = policy_scope(project.ticket_attribute_definitions).where(active: true).order(:position)
          render json: { data: defs.map { |d| serialize_definition(d) } }
        end
      end

      private

      # nil = every organisation in reach. The id is normalised like ActiveRecord would
      # (case, hyphens); one that cannot be a UUID casts to nil and matches nothing.
      def organisation_ids
        [UUID_TYPE.cast(params[:organisation_id].to_s)].compact if params[:organisation_id].present?
      end

      def serialize_definition(definition)
        {
          name: definition.name,
          field_type: definition.field_type,
          labels: definition.labels,
          options: definition.options,
          section: definition.section,
          position: definition.position,
          system: definition.system?
        }
      end
    end
  end
end
