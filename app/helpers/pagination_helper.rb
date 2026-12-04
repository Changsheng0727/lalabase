# frozen_string_literal: true

# Extracts pagination logic from views into testable helper methods.
# Used by shared/_pagination_nav.html.erb, shared/_pagination_nav_compact.html.erb
# and admin/common/_pagination.html.erb.
module PaginationHelper
  # Only lists whose bar sits inside a <turbo-frame> of that id. The saved views
  # stood here with `smart-folders-list` until 2026-11-19: a plain <div> on their
  # list and no element on their results, so the page-size select loaded nothing
  # (spec/system/saved_view_page_size_select_spec.rb). A list without a frame
  # loads the page (`_top`).
  FRAME_IDS = {
    'tickets' => 'tickets_list_frame',
    'time_sessions' => 'time_sessions_list_frame',
    'knowledge' => 'knowledge_results'
  }.freeze

  # The meetings lists, project page and "Alle Meetings": their links carry the
  # whitelisted list state (Meetings::ListState), never the raw address.
  MEETING_LIST_CONTROLLERS = %w[meetings meetings_overview].freeze

  # A list a page asks for again by itself says so in its address (?live=1, the
  # open list of the conversations). The word says how the request was sent, not
  # what it asks for: a link of the bar drawn in such an answer leads to the page
  # a person opens, never to the list alone.
  SENT_BY_THE_PAGE_PARAM = 'live'

  ITEMS_OPTIONS_COMPACT = [10, 20, 50].freeze
  ITEMS_OPTIONS_FULL    = [5, 10, 20, 50].freeze

  # Computes the display text for the pagination info, e.g. "1 – 20 of 36".
  # nil for a page without rows: an empty list, or a page behind the last one
  # (Pagination::Page#from and #to are 0 there, and there is no range to name).
  def pagination_info_text(pagy)
    return nil if pagy.from.zero?

    "#{pagy.from} – #{pagy.to} #{t('views.shared.pagination.of')} #{pagy.count}"
  end

  # Determines the Turbo Frame ID based on the controller or an explicit parameter.
  def pagination_frame_id(frame_id: nil)
    return frame_id if frame_id.present?

    FRAME_IDS[controller_name] || '_top'
  end

  # Determines the frame ID for the items-per-page dropdown.
  # For tickets: if a ticket is selected → reload only the list,
  # otherwise → the whole page (_top).
  def pagination_items_frame(frame_id:, selected_object: nil)
    if controller_name == 'tickets'
      has_selected = selected_object.present? || params[:ticket_id].present? || action_name == 'show'
      has_selected ? 'tickets_list_frame' : '_top'
    else
      frame_id
    end
  end

  # Builds the URL for one pagination link of the full bar and of the admin bar:
  # the address of this request, another page.
  #
  # PATH FIRST, not url_for. The previous version handed url_for a bare options
  # hash and let Rails work out the route; for a page without route-defining
  # params that raises "arguments passed to url_for can't be handled", i.e. a
  # 500. Measured on /admin/accounts with 26 accounts: the list did not fail on
  # page 2, it failed on page ONE, because the view renders the nav as soon as
  # more than one page exists. The whole screen was gone past 25 accounts.
  #
  # A DENYLIST, not an allowlist. The old permit list named nine parameters, so
  # every screen with a tenth silently dropped it on every page change: the
  # billing list's `on` (the reference date the whole page is about) and the
  # admin account search both disappeared. An allowlist here has to be extended
  # by whoever adds a filter, and nothing tells them -- the link still works, it
  # just forgets. Turned around: keep what the request carries, drop the few
  # things that must not travel.
  # Control parameters only. A FILTER must travel, or page 2 quietly answers a
  # different question than page 1 -- the rule this list exists to enforce.
  #
  # ticket_id came out on 31.08.2026: it is a filter on the time list, not a
  # control parameter, and it had been dropped here since the list was turned
  # around. It went unnoticed while that list's frame did not advance the
  # address; once it did, paging away from a ticket-filtered list left an
  # address without the filter, and the filter pills rebuild from that address.
  PAGE_URL_DROP_PARAMS = %w[
    controller action format script_name original_script_name
    authenticity_token _method commit
  ].freeze

  def page_url_for(page)
    query = request.query_parameters.except(*PAGE_URL_DROP_PARAMS)
    query['page'] = page.to_s

    query_string = query.reject { |_, value| value.blank? }.to_query
    "#{page_url_base_path}#{'?' if query_string.present?}#{query_string}"
  end

  # The request path WITHOUT the format extension.
  #
  # A pagination link points at the same screen, one page further -- never at
  # another representation of it. Rendering the nav during a .turbo_stream
  # request would otherwise produce links to .turbo_stream, and every click
  # would answer with a stream where a page was meant.
  #
  # Asking path_parameters[:format] rather than stripping a regex is what makes
  # this exact: it removes only what ROUTING recognised as the format. That also
  # covers the case the deleted Pageable#sanitize_base_path was built for --
  # `/tickets.d2ddf7cf-4a48-...` -- because Rails parses that trailing UUID AS a
  # format. Its regex treated the symptom; this reads the cause.
  def page_url_base_path
    path = request.path
    format = request.path_parameters[:format]
    return path if format.blank?

    path.delete_suffix(".#{format}")
  end

  # Builds the URL for a pagination page (prev/next).
  def pagination_page_url(_pagy, page, organisation: nil, project: nil, sort_params: {}, smart_folder_id: nil, base_path: nil)
    return '#' unless page

    base = base_path || pagination_base_path(organisation: organisation, project: project)
    query = pagination_query_params(sort_params: sort_params, smart_folder_id: smart_folder_id)
    query[:page] = page

    # For tickets on show pages, generate absolute URLs (Turbo compatibility)
    base = "#{request.protocol}#{request.host_with_port}#{base}" if controller_name == 'tickets' && base.start_with?('/')

    with_query(base, query)
  end

  # Builds the URL for an items-per-page option.
  def pagination_items_url(items_count, organisation: nil, project: nil, sort_params: {}, smart_folder_id: nil, base_path: nil)
    base = base_path || pagination_base_path(organisation: organisation, project: project)
    query = pagination_query_params(sort_params: sort_params, smart_folder_id: smart_folder_id)
    query[:items] = items_count
    query.delete(:page)

    with_query(base, query)
  end

  private

  # A base may already carry a query: the time list address takes its project
  # filter there (time_list_path). Then the join is "&", never a second "?",
  # which turned "...?project_id_filter=P?items=20" into a filter on a project
  # id of "P?items=20" (Zweitreview of #675).
  def with_query(base, query)
    "#{base}#{base.include?('?') ? '&' : '?'}#{query.to_query}"
  end

  # Determines the base path depending on the controller context.
  def pagination_base_path(organisation: nil, project: nil)
    org = organisation || @current_organisation || @organisation
    proj = project || @project

    case controller_name
    when 'tickets'
      pagination_tickets_base_path(org, proj)
    when 'time_sessions'
      pagination_time_sessions_base_path(org, proj)
    when 'meetings'
      org && proj ? organisation_project_meetings_path(org, proj) : request_base_path
    when 'notes'
      org && proj ? organisation_project_notes_path(org, proj) : request_base_path
    when 'documents'
      org && proj ? organisation_project_documents_path(org, proj) : request_base_path
    else
      request_base_path
    end
  end

  def pagination_tickets_base_path(org, proj)
    org_id = params[:organisation_id] || org&.id
    proj_id = params[:project_id] || proj&.id

    if org_id && proj_id
      "/org/#{org_id}/projects/#{proj_id}/tickets"
    elsif request.path =~ %r{/org/([^/]+)/projects/([^/]+)}
      "/org/#{::Regexp.last_match(1)}/projects/#{::Regexp.last_match(2)}/tickets"
    else
      path = request_base_path
      path.sub(%r{/tickets/[^/]+$}, '/tickets')
    end
  end

  def pagination_time_sessions_base_path(org, proj)
    return request_base_path unless org

    # One list; a project is a filter on it (doc/zeiten_eine_liste_plan.md).
    time_list_path(org, project: proj)
  end

  # Collects query parameters for pagination URLs.
  # Passes through ALL current query parameters (preserves filter state on page/items change),
  # only removes the 'page' param (pagination is set by the caller) and what says how a
  # request was sent (SENT_BY_THE_PAGE_PARAM).
  def pagination_query_params(sort_params: {}, smart_folder_id: nil)
    url_params = (MEETING_LIST_CONTROLLERS.include?(controller_name) ? meeting_list_state.merge(params.permit(:meeting_id, :new).to_h) : request.query_parameters.deep_dup).with_indifferent_access
    url_params.delete(:page)
    url_params.delete(SENT_BY_THE_PAGE_PARAM)

    url_params[:smart_folder_id] = smart_folder_id if smart_folder_id.present?
    url_params[:filter] = params[:filter].to_unsafe_h if params[:filter].respond_to?(:to_unsafe_h)

    if sort_params.present?
      clean = sort_params.dup
      clean.delete(:project_id) if controller_name == 'tickets'
      url_params.merge!(clean)
    end

    url_params
  end

  # Cleaned-up base path from the current request.
  def request_base_path
    path = (request.path_info || request.path).split('?').first
    path.gsub(%r{/undefined$}, '')
  end
end
