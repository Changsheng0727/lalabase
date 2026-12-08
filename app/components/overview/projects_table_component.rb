# frozen_string_literal: true

# Overview widget: the per-project table (plan of the overview 5.4): open tickets, overdue tickets,
# hours not billed yet, last activity. Thin presentation wrapper around the shared
# Dashboard::DailyBriefing#projects_overview (already Policy::Scope-gated). Permission-only
# should_render? (always true): the table is org-wide and self-scopes, so an empty result is shown via
# the in-component empty state, not a hidden widget.
#
# Every count of a row links to the list that shows exactly those tickets: the project's ticket list with the
# project's own inactive status values excluded (open), and with the due preset "overdue" on top
# (overdue). The count and the list judge "open" by the same option values, every spelling of a
# value included; the list compares them as written, the count without case, which differs only for
# a ticket whose status was stored in a case none of its options spells.
#
# No column "without a person" (the plan asked for one): the ticket list cannot filter for "nobody
# assigned" yet, and a count whose link cannot show its tickets waits for that filter.
#
# No state label ("Achtung", "Läuft", D6): a number that needs attention is marked instead, in colour
# AND weight (rule 3). Overdue counts are red, the colour of too late (F53); the last activity of a
# project with open tickets none of which moved for STALE_DAYS days is marked as well, with its
# reason in words for a screen reader and in the title. The mark asks the open tickets only
# (open_moved_at), the date shown is the last change of any ticket.
#
# Hours are written by the reader's number format, like the sentence above the widgets. The total
# of the hours links nowhere: it sums the rows shown, and the time list filters one project or none
# (and then shows archived and left-out projects too). "Zeit und Abrechnung" links them all.
#
# The hours COLUMN is gated on time access (show_billing?): the figures are already scoped to 0 for a
# viewer without time_sessions:read, but the column itself is hidden from them rather than shown as a
# row of zeros — consistent with billing_overview / the org_stats_cards card.
#
# Project selection (config from the editor): `mode` picks WHICH projects show — all (default),
# `selected` (an explicit `selected_ids` list), `pinned` (sidebar-nav pins), or `with_entries`
# (open tickets, unread notifications OR not-yet-billed hours). The filter runs in-memory over the shared
# briefing's already policy-scoped projects_overview, so it adds no query and can never surface a
# project the viewer may not see (stale/inaccessible ids simply drop out).
class Overview::ProjectsTableComponent < ViewComponent::Base
  # Single source of truth for the selection modes, shared by all three call sites: the registry
  # `parse` (save whitelist), this component (render whitelist + filter), and the editor radio group.
  # DEFAULT_MODE is the unfiltered table and is never persisted (parse strips it). The editor offers
  # DEFAULT_MODE first, then the SELECTION_MODES; each mode's i18n label is "...mode_<mode>".
  DEFAULT_MODE = 'all'
  SELECTION_MODES = %w[selected pinned with_entries].freeze
  EDITOR_MODES = ([DEFAULT_MODE] + SELECTION_MODES).freeze
  # A project with open tickets where no ticket moved for this long: its last activity is marked.
  STALE_DAYS = 10
  UNBILLED_STATUS_FILTERS = %w[in_billing without_billing].freeze

  def initialize(organisation:, user:, briefing:, mode: nil, selected_ids: nil)
    @organisation = organisation
    @user = user
    @briefing = briefing
    @mode = mode.to_s.presence_in(SELECTION_MODES) # nil/forged => all
    @selected_ids = Array(selected_ids).map(&:to_s)
  end

  def should_render?
    true
  end

  private

  attr_reader :organisation, :user, :briefing

  # Whether to show the billing-hours columns: only for a viewer with time access in some project
  # (the org primitive). Current memoises the underlying check, so calling this per row is cheap.
  def show_billing?
    Current.area_access_anywhere?(user, organisation, :time_sessions, :read)
  end

  def project_rows
    @project_rows ||= filter_rows(briefing.projects_overview)
  end

  # Applies the configured selection mode. One place so body, footer totals and the empty state
  # all agree on the same filtered set.
  def filter_rows(rows)
    case @mode
    when 'selected'     then rows.select { |r| @selected_ids.include?(r[:project].id.to_s) }
    when 'pinned'       then rows.select { |r| user.sidebar_pins.project_pinned?(organisation, r[:project].id) }
    when 'with_entries' then rows.select { |r| row_has_entries?(r) }
    else rows
    end
  end

  # "Has entries" = an open ticket, an unread in-app notification OR any not-yet-billed hours (both
  # billed:false buckets count — in billing and not billed, per the unbilled definition).
  def row_has_entries?(row)
    row[:open_count].positive? || row[:unread_count].positive? || row[:unbilled_hours].positive?
  end

  # Open tickets, and none of them moved for STALE_DAYS days.
  def stale?(row)
    row[:open_count].positive? &&
      (row[:open_moved_at].nil? || row[:open_moved_at] < STALE_DAYS.days.ago)
  end

  def hours(value)
    t('dashboard.briefing.sections.projects.table.hours', hours: helpers.number_with_precision(value, precision: 1))
  end

  # The project's ticket list, narrowed to its open tickets: the inactive status values (done and
  # backlog, by the project's own options) excluded. A project without such values needs no filter.
  def open_tickets_path(project, due_date: nil)
    inactive = inactive_status_options.fetch(project.id, [])
    filter = {}
    filter[:status] = inactive if inactive.any?
    filter[:due_date] = [due_date] if due_date
    params = filter.any? ? { filter: filter } : {}
    params[:filter_op] = { status: 'not' } if inactive.any?
    helpers.organisation_project_tickets_path(organisation_id: organisation.id, project_id: project.id, **params)
  end

  def overdue_tickets_path(project)
    open_tickets_path(project, due_date: 'overdue')
  end

  def unbilled_hours_path(project)
    helpers.organisation_time_sessions_path(
      organisation, project_id_filter: project.id, status_filters: UNBILLED_STATUS_FILTERS, date_range: 'all'
    )
  end

  # One read for every row: the inactive status values of each project, as its options spell them.
  def inactive_status_options
    @inactive_status_options ||= TicketAttributeDefinition.status_options_by_project_with_functions(
      project_rows.map { |row| row[:project].id }, Tickets::OpenWork::INACTIVE_SYSTEM_FUNCTIONS
    )
  end

  # Mode-specific empty-state copy so an empty table explains WHY it is empty (no selection / no
  # pins / nothing open) instead of the generic "no access" line, which only fits the `all` mode.
  def empty_state_message
    case @mode
    when 'selected'     then t('dashboard.briefing.sections.projects.empty_selected')
    when 'pinned'       then t('dashboard.briefing.sections.projects.empty_pinned')
    when 'with_entries' then t('dashboard.briefing.sections.projects.empty_with_entries')
    else t('dashboard.briefing.sections.projects.empty')
    end
  end

  # Footer totals. Rounded to match the per-row hour formatting.
  def total_open
    project_rows.sum { |r| r[:open_count] }
  end

  def total_overdue
    project_rows.sum { |r| r[:overdue_count] }
  end

  def total_unbilled
    project_rows.sum { |r| r[:unbilled_hours] }.round(1)
  end

  def current_organisation
    organisation
  end
end
