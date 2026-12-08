# frozen_string_literal: true

# The ONE owner of "which rows are this user's inbox, seen through a Personal
# Access Token": recipient = user, in_app channel, not archived, organisation
# within the token's reach and project within the token's project links of that
# organisation, or no project at all (system messages). Shared by
# GET /api/v1/notifications and the MCP tool list_notifications (D4), so the two
# surfaces cannot drift and the token's project scope holds on both. Before it,
# the HTTP endpoint stopped at the organisation: a token linked to one project
# listed the rows of every project.
#
# Reads across organisations WITHOUT a tenant (ActsAsTenant.without_tenant; the
# precedent is this endpoint and TimeSessionsController#open). That is why every
# filter is explicit HERE and nowhere else: the recipient filter is the ownership
# check, the reach is the token contract, and a caller only ever narrows what it
# gets. .call returns a loaded Page with the associations the Serializer reads
# preloaded; .relation is for a bulk write and runs inside the caller's
# without_tenant block.
#
# The argument contract lives here too, for both surfaces: an unusable value
# (status, since, arrived_since, organisation_id, organisation_ids, kinds, q,
# project_id, page, per_page) raises InvalidArgument instead of silently taking a
# default, and a project_id or an organisation outside what the token and the
# person reach raises a NotReachable with one wording per kind (the project's is
# the seam's own), so a missing one and one the token may not see read alike (no
# existence leak).
#
# The client's narrowing (API 1.17, notifications.filters): organisation_ids,
# kinds (Notifications::Kinds) and q. Only the token list's path takes them
# (.call, #page; the API's q is `search` here); the web's readers (.reading, .stamp, #unread_per_organisation)
# and .relation never do. They narrow what the rights let through, never the
# other way round (#base), and every counter of the page counts the same narrowed
# rows, so a count tells nothing the rows would not show.
#
# listed_elsewhere (API 1.18, notifications.listed_elsewhere), on the same path
# only: `exclude` leaves out the rows that have a place of their own, a row
# about a conversation where conversations are on (Inbox::ListedElsewhere, the
# one owner of which rows those are), from the rows and from every counter of
# the page. Without it, and with `include`, the token inbox lists and counts
# them as before; the web's readers and .relation never take it.
#
# bundle (API 1.22, notifications.bundles), on the same path only: `subject`
# answers one row per subject (ticket, project, conversation) instead of one
# per notification, the list the web inbox shows. Which row speaks for a bundle
# and where it stands is Notifications::SubjectBundle's rule, shared with the
# web. A bundle is made of the rows the request lets through (rights, status,
# filters, listed_elsewhere): with status=unread it holds unread rows only.
# `total` counts bundles then; `unread_total` and `by_organisation` keep
# counting notifications. The two cursors cut rows, not bundles, and are
# refused with it. Without it, and with `none`, every answer is as before.
#
# Entry point: call
module Notifications
  class InboxQuery
    STATUSES = %w[unread read all].freeze
    DEFAULT_STATUS = 'unread'
    # Whether the page lists the rows that have a place of their own; the first is the default.
    LISTED_ELSEWHERE = %w[include exclude].freeze
    # Whether the page lists notifications or one row per subject; the first is the default.
    BUNDLES = %w[none subject].freeze
    MAX_PER_PAGE = 100
    DEFAULT_PER_PAGE = 25
    # Distinct choices after canonicalizing UUIDs and kind names.
    MAX_CHOICES = 100
    # Characters of the search text q after trimming.
    MAX_QUERY_LENGTH = 200
    # A search that is a ticket number, with or without "#": compared whole
    # (#search_rows). Nine digits stay inside the integer column.
    NUMBER_SEARCH = /\A#?(\d{1,9})\z/
    # Far beyond any real inbox (100_000 pages of MAX_PER_PAGE rows), close
    # enough to keep (page - 1) * per_page inside PostgreSQL's OFFSET range: an
    # unbounded page number overflowed bigint and answered a 500.
    MAX_PAGE = 100_000
    # Hex characters of the stamp (.stamp): 96 bits, enough to tell two states apart.
    STAMP_LENGTH = 24
    # The two numbers of an organisation without an unread row (#unread_per_organisation).
    NO_UNREAD = { unread: 0, unread_listed: 0 }.freeze
    # The wording Mcp::ToolCall answers for a project outside the token's scope.
    # Deliberately the same string on both sides (the seam's gate and this filter),
    # so a client cannot tell a missing project from a hidden one by the message.
    PROJECT_NOT_REACHABLE = 'Project not found or not accessible.'
    ORGANISATION_NOT_REACHABLE = 'Organisation not found or not accessible.'
    # A caller-supplied argument the query cannot honour. Both surfaces turn it
    # into their clean "bad input" answer (400 / tool error), never a 500.
    class InvalidArgument < ArgumentError; end
    # A filter the token or the person cannot reach (or that does not exist): the
    # HTTP API answers 404 like every other out-of-scope project, the MCP tool its
    # not_found. Both surfaces rescue this parent.
    class NotReachable < InvalidArgument; end
    class ProjectNotReachable < NotReachable; end
    class OrganisationNotReachable < NotReachable; end

    # by_organisation: [{ id:, name:, unread: }] per organisation in view (#organisations_in_view),
    # the unread_total slice split by organisation, zeros included. With an all-organisations
    # token it is the cockpit tile of every organisation (unread_count_parity_spec.rb).
    #
    # bundles: nil for a list of notifications. For a list of bundles
    # { row id => { total:, unread:, unread_loud:, arrived_at: } }: how many of the
    # listed rows the row stands for, how many of them are unread, how many of
    # those are not quiet (Notifications::RowLine.quiet_condition; the serializer
    # turns it into bundle.quiet), and the newest arrival among them (what the
    # bundles are ordered by).
    Page = Struct.new(:rows, :page, :per_page, :total, :unread_total, :since, :arrived_since, :by_organisation,
                      :bundles, keyword_init: true)

    # @return [Page] rows newest first (#relation says by which time), with actor/organisation/project/notifiable preloaded
    def self.call(user:, reach:, status: nil, since: nil, arrived_since: nil, project_id: nil, organisation_id: nil,
                  organisation_ids: nil, kinds: nil, search: nil, listed_elsewhere: nil, bundle: nil, page: nil,
                  per_page: nil)
      new(user: user, reach: reach, status: status, since: since, arrived_since: arrived_since, project_id: project_id,
          organisation_id: organisation_id, organisation_ids: organisation_ids, kinds: kinds, search: search,
          listed_elsewhere: listed_elsewhere, bundle: bundle)
        .page(page: page, per_page: per_page)
    end

    # Whether a `bundle` value asks for bundles, read like status (trimmed, any
    # case): absent, blank and `none` do not, `subject` does. Anything else is
    # refused, a list or a hash too. One reader for the list and for the row
    # actions that take the parameter (Api::V1::NotificationsController).
    def self.bundled?(value)
      return false if value.nil?

      raw = value.is_a?(String) ? value.strip.downcase : nil
      return false if raw && (raw.empty? || raw == BUNDLES.first)
      return true if raw == BUNDLES.last

      raise InvalidArgument, "invalid bundle #{value.inspect} (expected one of #{BUNDLES.join(', ')})"
    end

    # The unpaginated rows for a bulk write or a member lookup. Lazy: the caller
    # runs it inside ActsAsTenant.without_tenant.
    def self.relation(user:, reach:, status: nil, since: nil, project_id: nil, include_archived: false)
      new(user: user, reach: reach, status: status, since: since, project_id: project_id,
          include_archived: include_archived).relation
    end

    # One row by its id, for an action on it: the row only if it is the person's,
    # within the reach, and one they may still see (archived ones included). nil for
    # every other case, so a foreign row, a hidden one and a missing one read alike.
    # Reads tenant-free itself; the caller acts on the row under the row's tenant.
    def self.row(user:, reach:, id:)
      return nil unless Lalabase::Uuid.valid?(id.to_s)

      ActsAsTenant.without_tenant do
        relation(user: user, reach: reach, status: 'all', include_archived: true).find_by(id: id)
      end
    end

    # The rows of the web inbox above the organisations (AllInboxesController), for
    # a caller that filters and pages them itself (Inbox::MasterListPresenter, as the
    # inbox of one organisation does). The block runs tenant-free and gets
    #   rows:   every row within the reach, archived ones included, unordered; with
    #           organisation_id only that organisation's
    #   counts: unread per organisation in view, always over the whole reach, so a
    #           list narrowed to one organisation still names the others
    #           ([{ id:, name:, unread:, unread_listed: }], #unread_per_organisation)
    #   listed_elsewhere: the ids of the organisations in which a row about a
    #           conversation has a place of its own (Inbox::ListedElsewhere), for the
    #           seam of the list (Inbox::MasterListPresenter.narrow). The rows still
    #           hold those rows; the seam leaves them out
    # ⚠️ Whatever the caller renders has to be LOADED inside the block: the page
    # has no tenant, and a row that loads a tenanted association later raises
    # NoTenantSet. A relation built here stays tenant-free, a lazy association does not.
    def self.reading(user:, reach:, organisation_id: nil)
      whole = new(user: user, reach: reach, status: 'all', include_archived: true)
      shown = organisation_id.present? ? whole.narrowed_to(organisation_id) : whole
      ActsAsTenant.without_tenant do
        yield shown.relation.unscope(:order), whole.unread_per_organisation, whole.listed_elsewhere_ids
      end
    end

    # An opaque stamp of the rows the person may see within the reach, archived ones
    # included: equal as long as nothing a list of the page above the organisations
    # could show has changed. A row that is listed in a place of its own
    # (Inbox::ListedElsewhere: a row about a conversation, where conversations are
    # switched on) is no row of that list and moves nothing: the query asks which
    # organisations those are itself, so the page and the job get the same answer
    # for the same person. The page draws it with its list,
    # Notifications::UnreadSignals sends it as the live signal
    # (Notifications::Streams.all_inboxes); a signal with the stamp the page drew is
    # the echo of the person's own action and raises no banner.
    #
    # Fingerprints every row, over the same rows as .reading (the one inbox rule
    # per organisation): a row the person may not see changes nothing. A maximum
    # timestamp misses an older write that commits after a newer one. Include
    # state explicitly for bulk changes, which do not touch updated_at. The DB
    # aggregates fixed-size row digests; Ruby receives only one digest, keyed
    # (HMAC) so the public stamp reveals nothing about the rows behind it.
    def self.stamp(user:, reach:)
      ActsAsTenant.without_tenant { new(user: user, reach: reach, status: 'all', include_archived: true).stamp }
    end

    def self.stamp_key
      @stamp_key ||= Rails.application.key_generator.generate_key('notifications/inbox_query/stamp', 32)
    end
    private_class_method :stamp_key

    # What a row shows as its title and the polymorphic preload does not reach.
    # Document#title reads current_version, a tenanted belongs_to: without this a
    # page of document rows costs one query per row, and a page without a tenant
    # cannot render them at all.
    def self.preload_titles(rows)
      documents = rows.filter_map(&:notifiable).grep(Document)
      return if documents.empty?

      ActiveRecord::Associations::Preloader.new(records: documents, associations: :current_version).call
    end

    def initialize(user:, reach:, status: nil, since: nil, arrived_since: nil, project_id: nil, organisation_id: nil,
                   organisation_ids: nil, kinds: nil, search: nil, listed_elsewhere: nil, bundle: nil,
                   include_archived: false)
      @user = user
      @reach = reach
      @status = parse_status(status)
      @since = parse_since(since, name: 'since')
      @arrived_since = parse_since(arrived_since, name: 'arrived_since')
      @organisation_ids = parse_organisation_ids(organisation_ids, singular: organisation_id)
      @organisation_id = parse_organisation_id(organisation_id)
      @project_id = parse_project_id(project_id)
      @kinds = parse_kinds(kinds)
      @search = parse_search(search)
      @without_listed_elsewhere = parse_listed_elsewhere(listed_elsewhere)
      @bundled = parse_bundle(bundle)
      @include_archived = include_archived
    end

    def page(page:, per_page:)
      page_number = parse_page(page)
      limit = parse_per_page(per_page)
      ActsAsTenant.without_tenant do
        listed = @bundled ? Notifications::SubjectBundle.listed(relation) : relation
        rows = listed.limit(limit).offset((page_number - 1) * limit)
                     .preload(:actor, :organisation, :project, :notifiable).to_a
        self.class.preload_titles(rows)
        unread_by_organisation = base.unread.group(:organisation_id).count
        total = @bundled ? Notifications::SubjectBundle.count(relation) : relation.count
        Page.new(rows: rows, page: page_number, per_page: limit, total: total,
                 unread_total: unread_by_organisation.values.sum, since: @since, arrived_since: @arrived_since,
                 by_organisation: by_organisation(unread_by_organisation), bundles: @bundled ? bundles_of(rows) : nil)
      end
    end

    # The same query for one organisation of the reach (.reading).
    def narrowed_to(organisation_id)
      self.class.new(user: @user, reach: @reach, status: @status, organisation_id: organisation_id,
                     include_archived: @include_archived)
    end

    # Unread per organisation in view, zeros included, for the page above the
    # organisations (.reading). Two numbers from ONE grouped query:
    #   unread:        everything the inbox rule counts, as Page#by_organisation
    #                  says it for the token inbox (the level rows of the sidebar)
    #   unread_listed: without the rows that are listed in a place of their own
    #                  (what the list of the notifications shows: its pill)
    def unread_per_organisation
      listed = Arel.star.count.filter(Inbox::ListedElsewhere.condition(organisation_ids: listed_elsewhere_ids).not)
      counts = base.unread.group(:organisation_id).pluck(:organisation_id, Arel.star.count, listed)
                   .to_h { |id, unread, unread_listed| [id, { unread: unread, unread_listed: unread_listed }] }
      organisations_in_view.map { |org| { id: org.id, name: org.name, **counts.fetch(org.id, NO_UNREAD) } }
    end

    # The organisations of the reach in which a row about a conversation is listed
    # in a place of its own. Asked of the organisations this query loads anyway
    # (#reach_organisations): no statement of its own, once per query object.
    def listed_elsewhere_ids
      @listed_elsewhere_ids ||= Inbox::ListedElsewhere.organisation_ids(organisations: reach_organisations.values)
    end

    # Two cursors, and the rows come ordered by the time the cursor in use cuts
    # on, so the first row of a page is the newest by that time: a client that
    # advances its cursor to the newest row of a page cannot skip a row further
    # down that is newer. The id breaks ties, so rows of one fanout pass cannot
    # straddle a page boundary twice.
    #
    # `since` cuts on when the row's latest event happened (Notification#happened_at,
    # the API's last_event_at), and without `arrived_since` the rows come by that
    # time: the cursor and the order of API 1.15, unchanged. A grouped row
    # (GroupKeyBuilder, through RowEvents.fold!) keeps its created_at and moves
    # this time forward, so on created_at a polling client would never see the
    # second to tenth comment on a ticket. A row the fanout writes late keeps the
    # old time of its event, though: a client polling with `since` misses it.
    #
    # `arrived_since` (API 1.16) cuts on when the row's latest event reached it
    # (the column last_event_at, RowEvents.arrival; the API's arrived_at), and
    # the rows come by that time, the order of the web inbox (Notification.recent):
    # a row written late, and a row an earlier event reached late, is newer than
    # every row before it. That is the cursor to poll by.
    #
    # Not a commit order: a row is stamped when the fanout writes it and seen
    # when the fanout's transaction commits (every recipient and the broadcast
    # in one, OutboxEvent#process!), by the clock of the process that wrote it,
    # and nothing bounds that wait. So a client that polls asks again from a
    # little before the newest arrived_at it saw, an overlap that has to cover
    # the longest delivery, and replaces every row it already holds by its id:
    # a row comes back whenever an event folds into it, an earlier event too
    # (the count and the arrival change, the id stays; the actor, the message
    # and happened_at name the event that happened last and may stay as they
    # were, RowEvents.fold!), and an unchanged row inside the overlap comes back
    # as it was (the tool description and the REST comment say so). A cursor
    # that follows commits would need a column of its own.
    def relation
      rel = base
      rel = rel.where("#{Notification::HAPPENED_AT_SQL} > ?", @since) if @since
      rel = rel.where('notifications.last_event_at > ?', @arrived_since) if @arrived_since
      rel = status_filter(rel)
      @arrived_since ? rel.recent : rel.by_happened_at
    end

    # See .stamp. Runs inside its without_tenant block.
    def stamp
      rows = Inbox::ListedElsewhere.without(base, organisation_ids: listed_elsewhere_ids)
      digest = rows.unscope(:order).pick(Arel.sql(<<~SQL.squish))
        MD5(COALESCE(STRING_AGG(
          MD5(ROW(notifications.id, notifications.state, notifications.updated_at,
                  notifications.last_event_at, notifications.group_count)::text),
          '' ORDER BY notifications.id
        ), ''))
      SQL
      digest ||= Digest::MD5.hexdigest('') # Active Record short-circuits an empty reach (.none).
      OpenSSL::HMAC.hexdigest('SHA256', self.class.send(:stamp_key), digest).first(STAMP_LENGTH)
    end

    private

    # See Page#bundles. Counted over every listed row of the page's subjects,
    # not over the page: a bundle's rows lie on no page of their own. Two
    # grouped queries whatever the page holds; the unread rows that are not
    # quiet are counted in the same query as the unread ones.
    def bundles_of(rows)
      return {} if rows.empty?

      of_page = relation.where(subjects_of(rows))
      total = Notifications::SubjectBundle.sizes(of_page)
      unread = Notifications::SubjectBundle.sizes_where(of_page.unread, Notifications::RowLine.quiet_condition.not)
      rows.to_h do |row|
        subject = [row.notifiable_type, row.notifiable_id]
        unread_count, unread_loud = unread.fetch(subject, [0, 0])
        [row.id, { total: total.fetch(subject, 1), unread: unread_count, unread_loud: unread_loud,
                   arrived_at: row.bundle_arrived_at }]
      end
    end

    # The condition "a row about one of these rows' subjects": one branch per type.
    def subjects_of(rows)
      table = Notification.arel_table
      rows.group_by(&:notifiable_type).map do |type, of_type|
        table[:notifiable_type].eq(type).and(table[:notifiable_id].in(of_type.map(&:notifiable_id)))
      end.reduce(:or)
    end

    # Everything except status and the two cursors: the slice `unread_total` counts over,
    # so the number next to a filtered page describes the same reach.
    def base
      rel = Notification.where(recipient_id: @user.id, channel: :in_app)
      rel = rel.inbox unless @include_archived
      rel = rel.where(organisation_id: @organisation_id) if @organisation_id
      rel = rel.where(organisation_id: @organisation_ids) if @organisation_ids
      rel = rel.where(project_id: @project_id) if @project_id
      rel = narrowed(within_reach(rel))
      # Only the token list asks for it (#initialize); .stamp leaves the same rows out itself.
      @without_listed_elsewhere ? Inbox::ListedElsewhere.without(rel, organisation_ids: listed_elsewhere_ids) : rel
    end

    # The client's kinds and search, on what the rights let through (#within_reach
    # first): a search that ran beside the rights would count what no row shows.
    def narrowed(rel)
      rel = rel.where(Notifications::Kinds.condition(@kinds)) if @kinds
      @search ? search_rows(rel) : rel
    end

    # The name of a row's organisation, and for a row about a ticket the ticket's
    # title and its number. Only tickets: the title the answer shows for a row
    # about a document, a note or a meeting (Notifications::Serializer#notifiable)
    # is not searched, by decision of the first version of the filters (one join,
    # on the primary key of tickets). A row about a conversation has no ticket and
    # no title; the message, the payload, the project and the actor are not
    # searched either. Name and title: ILIKE, any case, part of a word, with % _
    # and backslash taken as they are. The number only whole, with or without "#"
    # (NUMBER_SEARCH): "#12" finds ticket 12, not 120 or 312.
    def search_rows(rel)
      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(@search)}%"
      number = @search[NUMBER_SEARCH, 1]&.to_i
      ticket_join = <<~SQL.squish
        LEFT JOIN tickets ON tickets.id = notifications.notifiable_id AND notifications.notifiable_type = 'Ticket'
      SQL
      condition = 'organisations.name ILIKE :pattern OR tickets.title ILIKE :pattern'
      condition += ' OR tickets.number = :number' if number
      rel.joins(:organisation).joins(ticket_join).where(condition, pattern: pattern, number: number)
    end

    # One OR branch per organisation in reach: all of its rows, or (restricted
    # token) only the rows of the linked projects plus the project-less ones.
    # No organisation in reach means no rows, never all rows.
    #
    # Narrowed a second time by what the PERSON may currently see. The two are different
    # questions: a token's reach is written once when the token is made and never asked
    # again, while project access changes the day someone is taken off a project. A
    # notification needs both.
    #
    # Without the second narrowing this is the one door around the gate that FanoutService,
    # the inbox scope and EmailDeliveryJob all apply, and the widest one: for an
    # all_projects token the reach carries no project filter at all, so it would answer
    # with every project its owner has been removed from.
    def within_reach(rel)
      parts = @reach.organisation_ids.filter_map do |org_id|
        projects = currently_accessible_projects(org_id)
        next if projects.nil?

        inbox_query_readable_rows(rel, org_id)
      end
      parts.reduce { |acc, part| acc.or(part) } || rel.none
    end

    # The one rule of every inbox (Notification.readable, per area), narrowed to the
    # token's projects, for one organisation. Named so the per-organisation
    # resolution of the AREAS has a frame in the Prosopite stack, like
    # inbox_query_current_access below: for a role with rights in all projects it
    # reads one exclusion list per area and organisation, bounded by the
    # organisations the token names.
    def inbox_query_readable_rows(rel, org_id)
      Notification.readable(rel.where(organisation_id: org_id), @user, reach_organisations[org_id],
                            within: @reach.project_ids_for(org_id))
    end

    # The projects of one organisation the user may currently reach, as a RELATION, or nil
    # when they are no longer an active member of it.
    #
    # nil drops the whole branch, its project-less system messages included. Leaving an
    # organisation should not keep delivering its news, and unlike the inbox (which can only
    # ever render an organisation the user is inside of) this query can be asked about one
    # the token still names.
    def currently_accessible_projects(org_id)
      @accessible_projects ||= {}
      return @accessible_projects[org_id] if @accessible_projects.key?(org_id)

      @accessible_projects[org_id] = inbox_query_current_access(reach_organisations[org_id])
    end

    # Whether a caller-supplied project is one the person can reach TODAY, not merely one the
    # token names. Without it the endpoint grows a third answer: a project outside the reach
    # 404s, one inside it but lost answers 200 with an empty list, and telling those two apart
    # is exactly the existence signal the class header promises not to give.
    def currently_reachable_project?(project)
      projects = currently_accessible_projects(project.organisation_id)
      return false if projects.nil?

      projects.exists?(id: project.id)
    end

    # Named so the per-organisation resolution has its own frame in the Prosopite stack: the
    # bounded per-tenant loop is declared there once, by this name, instead of silencing
    # ProjectAccessService for every other caller in the app.
    #
    # ⚠️ Returns a RELATION, never a plucked array. For an account admin (or a global role
    # right) this IS the organisation's whole project list, so plucking wrote every project id
    # of that organisation into the statement: a predicate that means "no filter", spelled out
    # in full, growing with the data and scattering the plan cache. As a subquery it stays one
    # short predicate whatever the size. Same shape ProjectPolicy::Scope uses. Safe to build
    # here: a relation built inside without_tenant still renders tenant-free later (measured).
    #
    # ⚠️ Area-blind, deliberately and for now. accessible_projects without an `area:` answers
    # "may see the project at ALL", so someone left with access to a single area of a project
    # still receives its ticket notifications. The inbox answers identically (both ask
    # Notification.source_projects_for), so this is the older question, not one this seam
    # invented. Pinned in inbox_query_spec.rb so it stays a decision rather than an accident.
    #
    # The project set is Notification.source_projects_for, the same one the cockpit tile, the
    # badge and the inbox list count by (active projects only; until 2026-10-02 this took
    # archived ones too and an account admin's token counted more than the tile). It cannot
    # go through Notification.accessible_for itself, because the question spans several
    # organisations and that scope takes exactly one. One difference remains on purpose:
    # accessible_for lets every project-less row through, this drops them with an
    # organisation the user has left. The gate table in docs/architektur/seiteneffekt_ketten.md
    # names both owners.
    def inbox_query_current_access(organisation)
      return nil unless organisation
      return nil unless AccessCheck::ProjectAccessService.active_member?(@user, organisation)

      ActsAsTenant.without_tenant do
        Notification.source_projects_for(@user, organisation)
      end
    end

    def by_organisation(counts)
      organisations_in_view.map { |org| { id: org.id, name: org.name, unread: counts.fetch(org.id, 0) } }
    end

    # The organisations the counts are reported for: those in reach where the person is still
    # an active member (within_reach drops the others, rows and all), only the organisation of
    # project_id when one is given, in the order of Organisation.by_name (reach_organisations
    # is loaded in it, and a Hash keeps that order). currently_accessible_projects is memoised
    # by within_reach, so this costs no query of its own.
    def organisations_in_view
      organisations = reach_organisations.values.reject { |org| currently_accessible_projects(org.id).nil? }
      organisations = organisations.select { |org| org.id == @project_organisation_id } if @project_id
      organisations = organisations.select { |org| org.id == @organisation_id } if @organisation_id
      organisations = organisations.select { |org| @organisation_ids.include?(org.id) } if @organisation_ids
      organisations
    end

    # Loaded in ONE query rather than per branch: the org lookup itself has no business
    # being the thing that repeats. without_tenant because this walks several organisations
    # while Project and friends are tenant-scoped; a tenant left set by the caller would
    # silently empty every organisation but one.
    def reach_organisations
      @reach_organisations ||= ActsAsTenant.without_tenant do
        Organisation.where(id: @reach.organisation_ids).by_name.index_by(&:id)
      end
    end

    def status_filter(rel)
      case @status
      when 'read' then rel.read
      when 'all' then rel
      else rel.unread
      end
    end

    def parse_status(value)
      raw = value.to_s.strip.downcase
      return DEFAULT_STATUS if raw.empty?
      return raw if STATUSES.include?(raw)

      raise InvalidArgument, "invalid status #{value.inspect} (expected one of #{STATUSES.join(', ')})"
    end

    # The bound is a storable ISO 8601 timestamp (Lalabase::IsoTimestamp owns
    # that rule); absent means no bound, unusable means refused.
    def parse_since(value, name:)
      raw = value.to_s.strip
      return nil if raw.empty?

      Lalabase::IsoTimestamp.parse(raw) ||
        raise(InvalidArgument, "invalid #{name} #{value.inspect} (expected an ISO 8601 timestamp)")
    end

    # A malformed id is refused before it reaches the database (ActiveRecord
    # would cast it to NULL, the project-less rows). A well-formed id is then
    # resolved WITHOUT a tenant and checked against the reach, exactly like the
    # seam's own gate (Mcp::ToolCall#authorized_project).
    def parse_project_id(value)
      raw = value.to_s.strip
      return nil if raw.empty?
      raise InvalidArgument, "invalid project_id #{value.inspect} (expected a UUID)" unless Lalabase::Uuid.valid?(raw)

      project = ActsAsTenant.without_tenant { Project.find_by(id: raw) }
      raise ProjectNotReachable, PROJECT_NOT_REACHABLE unless @reach.project?(project)
      raise ProjectNotReachable, PROJECT_NOT_REACHABLE unless currently_reachable_project?(project)
      # With organisation_id as well, the project must lie in it: a project of
      # another organisation is no row of this inbox. The same for organisation_ids.
      raise ProjectNotReachable, PROJECT_NOT_REACHABLE if @organisation_id && project.organisation_id != @organisation_id
      raise ProjectNotReachable, PROJECT_NOT_REACHABLE if @organisation_ids&.exclude?(project.organisation_id)

      @project_organisation_id = project.organisation_id
      raw
    end

    # Like project_id: a malformed id is refused before the database. A
    # well-formed one is brought to the canonical spelling (it is compared as a
    # string with the ids of reach_organisations) and must be an organisation of
    # the token's reach where the person is still an active member.
    # currently_accessible_projects answers nil for both failures (an organisation
    # outside the reach is not among reach_organisations) and for one that does
    # not exist, so all read alike.
    def parse_organisation_id(value)
      raw = value.to_s.strip
      return nil if raw.empty?

      id = Lalabase::Uuid.dashed(raw) ||
           raise(InvalidArgument, "invalid organisation_id #{value.inspect} (expected a UUID)")
      raise OrganisationNotReachable, ORGANISATION_NOT_REACHABLE if currently_accessible_projects(id).nil?

      id
    end

    # Several organisations, each read like organisation_id: a malformed entry is
    # refused, a well-formed one brought to the canonical spelling and checked
    # against the reach and the person's membership, one out of reach (or missing)
    # raises the same OrganisationNotReachable. An empty choice is no choice. With
    # organisation_id as well the request contradicts itself.
    def parse_organisation_ids(value, singular:)
      ids = parse_list(value, name: 'organisation_ids') do |raw|
        Lalabase::Uuid.dashed(raw) || raise(InvalidArgument, refusal(:organisation_entry, shown: raw.inspect))
      end
      return unless ids
      raise InvalidArgument, refusal(:organisation_conflict) unless singular.to_s.strip.empty?

      ids.each do |id|
        raise OrganisationNotReachable, ORGANISATION_NOT_REACHABLE if currently_accessible_projects(id).nil?
      end
      ids
    end

    # Names of Notifications::Kinds, read like status (trimmed, any case). An
    # unknown one is refused, a kind for conversations too: there is none.
    def parse_kinds(value)
      kinds = parse_list(value, name: 'kinds', &:downcase)
      return nil unless kinds

      unknown = kinds - Notifications::Kinds::NAMES
      return kinds if unknown.empty?

      raise InvalidArgument,
            refusal(:unknown_kind, shown: unknown.first.inspect, names: Notifications::Kinds::NAMES.join(', '))
    end

    # The search text (the API's q): trimmed, blank is no search. A list or a hash is
    # refused, so is a NUL (PostgreSQL cannot hold one in a text) and a text above
    # MAX_QUERY_LENGTH characters.
    def parse_search(value)
      return nil if value.nil?
      raise InvalidArgument, refusal(:search_not_text) unless value.is_a?(String)
      raise InvalidArgument, refusal(:search_not_utf8) unless value.valid_encoding?
      raise InvalidArgument, refusal(:search_nul) if value.include?("\x00")

      text = value.strip
      return nil if text.empty?
      raise InvalidArgument, refusal(:search_too_long, max: MAX_QUERY_LENGTH) if text.length > MAX_QUERY_LENGTH

      text
    end

    # listed_elsewhere, read like status (trimmed, any case): absent, blank and
    # `include` list every row, `exclude` leaves out the rows that have a place of
    # their own. Anything else is refused, a list or a hash too.
    def parse_listed_elsewhere(value)
      return false if value.nil?

      raw = value.is_a?(String) ? value.strip.downcase : nil
      return false if raw && (raw.empty? || raw == LISTED_ELSEWHERE.first)
      return true if raw == LISTED_ELSEWHERE.last

      raise InvalidArgument, "invalid listed_elsewhere #{value.inspect} (expected one of #{LISTED_ELSEWHERE.join(', ')})"
    end

    # bundle, by .bundled?. The cursors cut rows by a time of their own; a bundle
    # cut by one would count a part of its subject and call it the whole, so the
    # two are refused together rather than answered with a number that misleads.
    def parse_bundle(value)
      bundled = self.class.bundled?(value)
      return bundled unless bundled && (@since || @arrived_since)

      raise InvalidArgument, 'bundle cannot be combined with since or arrived_since'
    end

    # A list parameter (name[] in a query string, an Array in JSON): nil when absent,
    # blank or without a non-blank entry. Canonicalize each choice before counting
    # distinct values against the limit.
    def parse_list(value, name:)
      return nil if value.nil? || (value.is_a?(String) && value.strip.empty?)
      raise InvalidArgument, refusal(:not_a_list, name: name) unless value.is_a?(Array)

      entries = value.filter_map do |entry|
        raise InvalidArgument, refusal(:entry_not_text, name: name) unless entry.is_a?(String)

        text = entry.strip
        yield(text) unless text.empty?
      end.uniq
      raise InvalidArgument, refusal(:too_many, name: name, max: MAX_CHOICES) if entries.size > MAX_CHOICES

      entries.presence
    end

    # The refusals of the filters of API 1.17 (organisation_ids[], kinds[], q), in
    # the token owner's language (Api::TokenAuthenticatable wraps the request),
    # like ListPaging's. The older refusals of this class (status, the cursors,
    # page, project_id, organisation_id) keep their English text as on 1.16.
    def refusal(key, **values)
      I18n.t("services.notifications.inbox_query.#{key}", **values)
    end

    # Absent means the first page; below 1 is read as 1 (the old clamp); a value
    # that is not a whole number, or a page no inbox has, is refused. Both
    # surfaces hand strings in (query string) or integers (JSON); an Array or a
    # nested hash arrives as neither and is refused too, where `.to_i` on it
    # used to raise NoMethodError into a 500.
    def parse_page(value)
      number = parse_integer(value, name: 'page')
      return 1 if number.nil?
      raise InvalidArgument, "invalid page #{value.inspect} (at most #{MAX_PAGE})" if number > MAX_PAGE

      [number, 1].max
    end

    def parse_per_page(value)
      number = parse_integer(value, name: 'per_page')
      return DEFAULT_PER_PAGE if number.nil? || number <= 0

      [number, MAX_PER_PAGE].min
    end

    # nil for absent; the Integer for a whole number (JSON integer or a numeric
    # string); InvalidArgument for anything else.
    def parse_integer(value, name:)
      return value.to_i if value.is_a?(Numeric)

      raw = value.is_a?(String) ? value.strip : nil
      return nil if raw.nil? && value.nil?
      return nil if raw && raw.empty?

      Integer(raw, 10, exception: false) ||
        raise(InvalidArgument, "invalid #{name} #{value.inspect} (expected a whole number)")
    end
  end
end
