# frozen_string_literal: true

module Lalabase
  module Tools
    # Lists the projects a token reaches and its owner may read, as JSON: the id nearly
    # every other tool asks for. The rows are those of GET /api/v1/projects, through the
    # same object (PersonalAccessTokens::ReachListing, D4). What differs is this tool's on
    # purpose: archived projects are left out unless asked for, an organisation out of
    # reach is not_found, the answer comes in pages, and a description is cut. REST keeps
    # 200 with an empty list and everything uncut, which is its contract.
    #
    # Token-scoped (scope_mode :token): there is no project yet to gate, this is how one
    # is found. A listed id passes the gate of Mcp::ToolCall: openable_only keeps what
    # that gate opens, which is narrower than the policy scope (a role holding nothing but
    # time tracking sees projects there and opens none). Held by
    # spec/services/personal_access_tokens/reach_listing_spec.rb, over every role key.
    #
    # Authorization (D7): the decision is the policy scope inside the listing, marked
    # with scoped_by_policy!. Not ProjectPolicy#index?: it says no to an active member
    # without a project, who gets an empty list and not a refusal, like every list here.
    class ListProjects < Base
      DEFAULT_PER_PAGE = 100
      MAX_PER_PAGE = 100
      # Enough to tell projects apart. A description can hold pages, and this list is
      # read in one go by an agent looking for an id.
      MAX_DESCRIPTION_CHARS = 500

      def self.scope_mode
        :token
      end

      def self.requires_actor?
        true
      end

      def self.authorization_mode
        :record
      end

      def self.tool_name
        'list_projects'
      end

      def self.foreign_text
        'the names and descriptions of projects, and the names of organisations'
      end

      def self.description
        'Lists the projects this token reaches and you may read as JSON, by organisation, then by ' \
          'name. Every id opens in the project tools as their project_id. Each row carries id, name, ' \
          "description (cut after #{MAX_DESCRIPTION_CHARS} characters), archived, organisation (id, name), " \
          'created_at and updated_at. Archived projects are left out unless include_archived is ' \
          'true, and only an account admin sees them at all. organisation_id narrows to one ' \
          "organisation. Supports page + per_page (at most #{MAX_PER_PAGE}, the default); meta.total " \
          'counts all pages.'
      end

      def self.input_schema
        {
          type: 'object',
          properties: {
            organisation_id: { type: 'string',
                               description: 'UUID of one organisation (list_organisations names them).' },
            include_archived: { type: 'boolean', description: 'Also list archived projects. Default false.' },
            page: { type: 'integer', description: 'Page number, 1-based.' },
            per_page: { type: 'integer', description: "Items per page (max #{MAX_PER_PAGE})." }
          },
          required: []
        }
      end

      def self.execute(args:, context:)
        return Result.new(error: 'token context missing') unless token_wide?(context)

        args = symbolized(args)
        page = whole_number(args.fetch(:page, 1))
        per_page = whole_number(args.fetch(:per_page, DEFAULT_PER_PAGE))
        return Result.invalid_input('page must be a whole number from 1') unless page&.positive?
        return Result.invalid_input('per_page must be a whole number from 1') unless per_page&.positive?

        organisation_ids = organisation_filter(args[:organisation_id], context)
        return organisation_ids if organisation_ids.is_a?(Result)

        scoped_by_policy!(context)
        rows = PersonalAccessTokens::ReachListing.new(reach: context.reach).projects(
          viewer: context.actor, organisation_ids: organisation_ids,
          include_archived: args[:include_archived] == true, openable_only: true
        )
        page_of(rows, page: page, per_page: [per_page, MAX_PER_PAGE].min)
      end

      # The Integer a value stands for, or nil. JSON Schema counts 2.0 as an integer, so the
      # SDK lets it through and a client that sends numbers as floats sends it.
      def self.whole_number(value)
        return value if value.is_a?(Integer)

        value.to_i if value.is_a?(Float) && value.finite? && value == value.floor
      end
      private_class_method :whole_number

      # nil (every organisation in reach), the one id asked for, or the Result to answer
      # instead. Outside the reach reads like missing, with list_notifications' wording.
      def self.organisation_filter(value, context)
        raw = value.to_s.strip
        return nil if raw.empty?

        id = Lalabase::Uuid.dashed(raw)
        return Result.invalid_input("invalid organisation_id #{raw.inspect} (expected a UUID)") if id.nil?
        return [id] if context.reach.organisation?(id)

        Result.new(error: Notifications::InboxQuery::ORGANISATION_NOT_REACHABLE, code: :not_found)
      end
      private_class_method :organisation_filter

      # The offset is compared first: a page beyond the end is an empty page, and one
      # too large for an Array index would raise on the slice.
      def self.page_of(rows, page:, per_page:)
        offset = (page - 1) * per_page
        slice = offset < rows.size ? rows[offset, per_page] : []
        json_result(
          { data: slice.map { |row| row.merge(description: cap_text(row[:description], MAX_DESCRIPTION_CHARS)) },
            meta: { page: page, per_page: per_page, total: rows.size } }
        )
      end
      private_class_method :page_of
    end
  end
end
