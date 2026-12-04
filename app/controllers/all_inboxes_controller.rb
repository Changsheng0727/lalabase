# frozen_string_literal: true

# The inbox above the organisations ("Alle Mitteilungen", GET /inbox): the list of the
# organisation's inbox with a wider reach, for a person with several organisations.
# Every row names its organisation; a row the lane has a kind for (a ticket, a
# note, an event of a project: Inbox::LaneKind) opens in the lane of this page
# (the lane of the organisation's inbox, whole: InboxLane), other rows leave for
# their organisation. The actions of a row (read, unread, archive, back from the
# archive) work in place, and so does the bulk bar on the rows that are ticked
# (read, archive). The page follows changes made elsewhere through one
# signal per person (Notifications::Streams.all_inboxes) and its own redraw
# (index as turbo_stream).
#
# Runs WITHOUT a tenant, like the cockpit, and never sets the session's
# organisation: looking at a row of organisation B must not move the organisation
# another tab works in. `org` (one organisation of the list) is therefore not
# called organisation_id, the name ApplicationController reads the tenant from.
# The lane is the one exception to "without a tenant": a request with the header
# Turbo-Frame: ticket_pane and ?notification= renders the pane alone, inside
# ActsAsTenant.with_tenant of the row's organisation, found per organisation
# under its own tenant (Notifications::Selection). The session stays where it
# is; what the lane writes goes to the organisation's own routes, which leave the
# session alone too (ApplicationController#full_page_request?).
#
# The rows come from Notifications::InboxQuery, the reader of the token inbox
# (API, MCP), with the reach of the person: recipient, in-app, and per
# organisation the one inbox rule (Notification.readable). Filters, paging and
# grouping are Inbox::MasterListPresenter's, and the list partials are those of
# organisations/notifications: the same list, not a second one.
#
# ⚠️ Everything a row shows is loaded inside the query's tenant-free read
# (presenter.load!). The views run after it, and a tenanted association loaded
# there raises NoTenantSet. Do not read a tenanted model in this action or its
# views outside that block.
class AllInboxesController < ApplicationController
  include InboxLane

  skip_before_action :load_tenant_from_session

  # An organisation the person cannot reach, one that does not exist and a
  # malformed id answer alike.
  rescue_from Notifications::InboxQuery::InvalidArgument do
    head :not_found
  end

  # The action of a row and the policy question it asks. One list for the routes,
  # the actions below and the actor's vocabulary.
  ROW_ACTIONS = {
    'mark_read' => { change: 'read', query: :mark_read? },
    'mark_unread' => { change: 'unread', query: :mark_unread? },
    'archive' => { change: 'archive', query: :archive? },
    # Whoever may archive may bring it back out, as in the inbox of an organisation.
    'unarchive' => { change: 'unarchive', query: :archive? }
  }.freeze

  # The action of the bulk bar and the policy question it asks.
  SELECTION_ACTIONS = {
    'mark_selection_read' => { change: 'read', query: :mark_all_read?, said: 'marked_read' },
    'archive_selection' => { change: 'archive', query: :archive_all?, said: 'archived' }
  }.freeze

  # The most rows one bulk action takes: ten pages of the list. More would hold
  # locks on thousands of rows in one transaction, and far above it the request
  # runs into the limit of parameters the server reads at all.
  MAX_SELECTION = 500

  # The lane's answer for every row it does not show (render_lane).
  LANE_MISSING = 'organisations/notifications/pane_missing'

  def index
    # A page whose address still names a conversation or the form that starts one is
    # led to the list of the conversations of its organisation (#messages_door). First:
    # the way of a person with one organisation into its inbox, the next line, keeps no
    # word of the address, and what it named would be lost there.
    if (door = messages_door)
      return redirect_to(door, status: :see_other)
    end
    return redirect_to(single_inbox_path) if single_inbox_path
    return render_lane if lane_request?

    @redraw_list = !(request.format.turbo_stream? && params[:part] == 'counts')
    load_list
    respond_to do |format|
      # With ?notification= the lane is drawn open and its frame loads this same
      # address by a request of its own: the page reads no ticket and keeps having
      # no organisation, the lane request has one (plan §5.4).
      format.html { @lane_address = request.fullpath if inbox_lane_requested? }
      # The live redraw (all_inboxes_live_controller, after a signal on
      # Notifications::Streams.all_inboxes): the list and every count, or with
      # part=counts the counts alone. The same reader and the same list state in
      # the address as the page, no second path.
      format.turbo_stream do
        @open_lane = redrawn_conversation_head if @redraw_list
        response.set_header('X-Inbox-Stamp', @stamp)
        render :live
      end
    end
  end

  # The actions of a row's "···" menu, in place: the row changes, the list stays
  # where it is. The list state travels in the address of the action (the row's
  # form carries it), so the answer redraws the list the reader was looking at.
  ROW_ACTIONS.each_key do |name|
    define_method(name) { change_row(ROW_ACTIONS.fetch(name)) }
  end

  # The actions of the bulk bar, on the rows that are ticked and on nothing else:
  # this page has no action on "everything", so a request without ids is refused.
  SELECTION_ACTIONS.each_key do |name|
    define_method(name) { change_selection(SELECTION_ACTIONS.fetch(name)) }
  end

  private

  # This page is the one above the organisations, whatever organisation a lane
  # request renders in (InboxHelper#inbox_above_organisations? asks this).
  def page_above_organisations?
    true
  end

  # Above the organisations the two lane parameters of the conversations
  # (?conversation=, ?new=conversation) are asked of the person: they name something
  # while one of their active organisations has conversations
  # (Conversations.enabled_for?). What they name stands in an organisation that is on: a
  # conversation found by Conversations::Locate only there
  # (#conversation_lane_organisation), the form only for Conversations.organisations_for,
  # and a row's lane asks the row's organisation. Asked once per request.
  def lane_conversations_on?
    return @lane_conversations_on if defined?(@lane_conversations_on)

    @lane_conversations_on = Conversations.enabled_for?(current_user)
  end

  # The door of a page (InboxLane#messages_door), above the organisations: the address
  # in the list of the conversations of the RIGHT organisation for what this page's
  # address names, or nil. Only a page is led on, never the frame of a lane.
  #   ?notification=<row>   a row about a conversation that is listed there: its own
  #                         organisation. Found through the inbox reader (the person's
  #                         own, within reach, still visible); everything else is no row.
  #   ?conversation=<id>    the organisation the person reads it in, through the read
  #                         rule (Conversations::Locate), if conversations are on there.
  #                         The address names the id as the rule read it, never as sent.
  #   ?new=conversation     #compose_door
  # An id the person does not read yields no address: the page answers as it does for an
  # id that names nothing.
  def messages_door
    return unless full_page_request?

    if params[:notification].present?
      row = Notifications::InboxQuery.row(user: current_user, reach: reach, id: params[:notification])
      messages_door_to(row.organisation_id, conversation: row.notifiable_id) if row && Inbox::ListedElsewhere.row?(row)
    elsif conversation_lane_param?
      organisation = conversation_lane_organisation
      messages_door_to(organisation, conversation: Lalabase::Uuid.dashed(params[:conversation])) if organisation
    elsif compose_lane_param?
      compose_door
    end
  end

  # Where the form that starts a conversation is, for a page above the organisations
  # that names it: with exactly one organisation the person may write in
  # (Conversations.organisations_for), the list of its conversations with the form in
  # the lane. With several there is no place to choose "In" at the moment: this inbox
  # again, with its list state and without the parameter. Never a guessed organisation.
  def compose_door
    organisations = Conversations.organisations_for(current_user).limit(2).to_a
    return messages_door_to(organisations.first, new: NEW_CONVERSATION) if organisations.one?

    all_inboxes_path(Inbox::MasterListPresenter.clean_filters(filter_params.to_h))
  end

  # The lane alone: only the header of a frame load makes one. The live redraw
  # (a stream) carries ?notification= in its address too and stays a redraw.
  # Switched on, ?conversation= and ?new=conversation name a lane as well
  # (InboxLane#inbox_lane_requested?), the missing one.
  def lane_request?
    turbo_frame_request_id == 'ticket_pane' && inbox_lane_requested?
  end

  # The pane of the chosen row, for the organisation of that row. Selection finds
  # it under the tenant of each organisation the person is an active member of
  # (no read across organisations); a row it does not find (another person's, a
  # hidden one, a mail row, an organisation the person left, a malformed id) gets
  # the missing pane, and so does a row the lane of the organisation would refuse
  # or has no kind for (Inbox::LaneKind): one body for every refusal on this page.
  # A row the lane shows (a ticket, an object in its own frame, an event card)
  # gets the lane of the organisation, whole.
  #
  # A lane without a row (?conversation=<id>, ?new=conversation) is that same missing
  # pane, whatever it names: a conversation and the form that starts one are shown in
  # the list of the conversations of their organisation, a page that names them is led
  # there (#messages_door), and a frame is never redirected. So is the lane of a row
  # about a conversation that is listed there (InboxLane#load_inbox_pane_context).
  def render_lane
    return render(partial: LANE_MISSING, layout: false) if params[:notification].blank?

    render_lane_in(Notifications::Selection.call(user: current_user, ids: [params[:notification].to_s]).keys.first)
  end

  def render_lane_in(organisation)
    return render(partial: LANE_MISSING, layout: false) unless organisation

    in_lane_organisation(organisation) do
      load_inbox_pane_context
      render partial: (LANE_SHOWN_STATES.include?(@pane_state) ? inbox_pane_partial : LANE_MISSING), layout: false
    end
  end

  # The organisation in which the person reads the conversation, if conversations are on
  # there (the instance switch or its own): a conversation of an organisation switched off
  # names nothing, like any other refusal.
  def conversation_lane_organisation
    organisation = Conversations::Locate.call(user: current_user, id: params[:conversation])
    organisation if organisation && Conversations.enabled_in?(organisation)
  end

  # The form that starts a conversation, above the organisations. "In" is chosen only
  # where the page says it (the list narrowed to one with `org`) or where there is
  # nothing to choose, never guessed; its recipients load from that organisation.
  # No address reaches it at the moment (#render_lane, #compose_door): it stays for the
  # place above the organisations that offers the form again.
  def render_compose_lane
    organisations = Conversations.organisations_for(current_user).to_a
    return render(partial: LANE_MISSING, layout: false) if organisations.empty?

    @compose = InboxLane.compose_state(organisation: compose_preset(organisations), lane: 'above',
                                       organisations: (organisations if organisations.size > 1))
    render partial: 'organisations/notifications/pane_compose', layout: false
  end

  def compose_preset(organisations)
    return organisations.first if organisations.one?

    chosen = Lalabase::Uuid.dashed(params[:org].to_s)
    organisations.find { |organisation| organisation.id == chosen } if chosen
  end

  # The organisation of the lane as the current one of this request, for its
  # tenant, the policies (they decide by the tenant of the thread) and the three
  # readers in the ticket's partials (@current_organisation, current_organisation,
  # Current.organisation). Set before anything builds the view context, and put
  # back afterwards, also when the pane raises.
  def in_lane_organisation(organisation)
    saved = [@current_organisation, @current_membership, Current.organisation]
    ActsAsTenant.with_tenant(organisation) do
      @current_organisation = organisation
      @current_membership = current_user.active_memberships.find_by(organisation: organisation)
      Current.organisation = organisation
      yield
    end
  ensure
    @current_organisation, @current_membership, Current.organisation = saved
  end

  # The ticked rows are found per organisation, each under its own tenant
  # (Notifications::Selection: the policy scope of every organisation the person
  # is an active member of, no read across organisations). An id that is not the
  # person's own visible in-app row there (foreign, hidden, gone, malformed) is
  # left out without a word, so no answer tells one from the other. The policy
  # is asked under the tenant of each organisation the selection touches, and
  # the write (Actors::ChangeNotificationStates, one transaction over all of
  # them) sets the tenant itself; the session keeps its organisation.
  def change_selection(action)
    ids = selected_ids
    return refuse_selection(t('flash.notifications.nothing_selected')) if ids.empty?
    return refuse_selection(t('flash.all_inboxes.too_many_selected', count: MAX_SELECTION)) if ids.size > MAX_SELECTION

    # Reject an unreachable/malformed list filter before committing the write.
    Notifications::InboxQuery.new(user: current_user, reach: reach, organisation_id: params[:org])

    found = Notifications::Selection.call(user: current_user, ids: ids)
    found.each_key { |organisation| ActsAsTenant.with_tenant(organisation) { authorize :notifications, action[:query] } }
    result = Actors::ChangeNotificationStates.call(ids_by_organisation: found, change: action[:change],
                                                   current_user: current_user)
    raise Actors::ActorError, result.errors unless result.success?

    # The number of rows the reader ticked and the write found: a ticket counts
    # once, however many notifications about it went along.
    rows = found.values.sum(&:size)
    @said = rows.zero? ? t('flash.all_inboxes.none_changed') : t("flash.all_inboxes.#{action[:said]}", count: rows)
    load_list

    respond_to do |format|
      format.turbo_stream { render :update }
      format.html { redirect_to all_inboxes_path(list_address), notice: @said }
    end
  end

  # The ids of the bulk bar: a list of strings, each once. Anything else (a
  # single value, a nested hash) is no selection.
  def selected_ids
    Array(params.permit(ids: [])[:ids]).compact_blank.uniq
  end

  # Nothing was changed, and the list on the screen stays as it is.
  def refuse_selection(message)
    respond_to do |format|
      format.turbo_stream do
        @said = message
        render :refused, status: :unprocessable_content
      end
      format.html do
        redirect_to all_inboxes_path(Inbox::MasterListPresenter.clean_filters(filter_params.to_h).except('page')),
                    alert: message
      end
    end
  end

  # The address of the list a redraw shows, for the answer without a stream.
  def list_address
    query = @presenter.query_context
    query[:page] = @presenter.first_page if @presenter.first_page > 1
    query
  end

  # The row is found through the inbox reader (the person's own, within reach,
  # still visible): everything else is no row. Policy and write then run under
  # the tenant of the ROW, for this block only; the session keeps its organisation.
  def change_row(action)
    notification = Notifications::InboxQuery.row(user: current_user, reach: reach, id: params[:id])
    return head(:not_found) unless notification

    # Reject an unreachable/malformed list filter before committing the write.
    # InboxQuery owns this validation for the index and the refresh as well.
    Notifications::InboxQuery.new(user: current_user, reach: reach, organisation_id: params[:org])

    ActsAsTenant.with_tenant(notification.organisation) do
      authorize notification, action[:query]
      result = Actors::ChangeNotificationState.call(notification: notification, change: action[:change],
                                                    current_user: current_user)
      raise Actors::ActorError, result.errors unless result.success?

      # The browser matches this head by notification identity. The address may
      # no longer name the lane after a search, or may name a newer lane by the
      # time this response arrives.
      @open_lane = open_lane_head(notification)
    end
    # The lane's 5 s timer reads quietly: no toast.
    @action_type = action_name if params[:quiet].blank?
    load_list

    respond_to do |format|
      format.turbo_stream { render :update }
      format.html { redirect_to all_inboxes_path(list_address) }
    end
  end

  # Loaded under the acted row's tenant. The stream only replaces a head still
  # showing this notification, never another row's head. What the head links to is
  # the lane kind's answer (a ticket, a note, nothing for an event card); a row
  # without a kind has no lane and no head.
  def open_lane_head(notification)
    # Asking for the project reads what the kind is about here, inside the tenant, and the
    # kind keeps it: the view renders after this block and reads nothing more.
    kind = lane_kind_for_head(notification)
    return unless kind&.conversation? || kind&.project

    # The actor has written the new state onto this same object (it locks and reloads it).
    { notification: notification, kind: kind }
  end

  # The head of the conversation row the redrawn page has open (?notification= of its
  # address), loaded under the row's tenant like the head after a row action. A
  # conversation has no 5 s timer: its read asks the page for this redraw
  # (inbox-row-refresh:redraw), and here its head turns to "Als ungelesen". Another kind
  # of row redraws its head through its own timer, and while conversations are switched
  # off no row is a conversation: the redraw stays what it was.
  def redrawn_conversation_head
    notification = params[:notification].presence &&
                   Notifications::InboxQuery.row(user: current_user, reach: reach, id: params[:notification])
    return unless notification && notification.notifiable_type == Notification::CONVERSATION_TYPE

    ActsAsTenant.with_tenant(notification.organisation) do
      head = open_lane_head(notification)
      head if head&.dig(:kind)&.conversation?
    end
  end

  def reach
    @reach ||= PersonalAccessToken::Reach.for_person(current_user)
  end

  # Rows, counts per organisation and the number at "Ungelesen", for the page, the
  # live redraw and the answer of a row action alike. The stamp, counts and rows
  # must describe ONE snapshot: a row created and removed between these reads
  # must not leave a phantom row on screen carrying the original (current) stamp.
  #
  # A row about a conversation is no row of this list in an organisation where
  # conversations have a place of their own (Inbox::ListedElsewhere). The query
  # names those organisations once per request (`listed_elsewhere`) for the seam
  # of the list, and counts twice per organisation: `unread` (everything, for the
  # level rows of the sidebar) and `unread_listed` (what this list shows, for the
  # pill and the select of the organisations). The stamp leaves such rows out too.
  def load_list
    ApplicationRecord.transaction(isolation: :repeatable_read) do
      @stamp = Notifications::InboxQuery.stamp(user: current_user, reach: reach)
      filters = Inbox::MasterListPresenter.clean_filters(filter_params.to_h)
      Notifications::InboxQuery.reading(user: current_user, reach: reach,
                                        organisation_id: params[:org]) do |rows, counts, listed_elsewhere|
        @inbox_organisations = counts
        @presenter = Inbox::MasterListPresenter.new(
          page: params[:page],
          scope: Inbox::MasterListPresenter.narrow(rows, filters, time_zone: current_user.time_zone,
                                                                  listed_elsewhere_in: listed_elsewhere),
          params: filters, time_zone: current_user.time_zone,
          through_page: redraw? ? params[:through_page] : nil
        ).load!
        @presenter.load_conversation_facts!(current_user) unless @redraw_list == false
      end
      @unread_count = shown_organisations.sum { |organisation| organisation[:unread_listed] }
    end
  end

  # A redraw of a list already on the screen (a row action, the live redraw) keeps
  # the pages the endless scroll has added; a full visit starts at its page.
  def redraw?
    action_name != 'index' || request.format.turbo_stream?
  end

  # With fewer than two organisations there is nothing above them: the inbox of
  # the one organisation, or wherever a person without any belongs.
  def single_inbox_path
    return @single_inbox_path if defined?(@single_inbox_path)

    organisations = current_user.active_organisations.limit(2).to_a
    @single_inbox_path =
      case organisations.size
      when 0 then user_home_path(current_user)
      when 1 then organisation_notifications_path(organisations.first)
      end
  end

  # The organisations the list shows: all in view, or the one `org` names. The
  # number at "Ungelesen" counts what the list can show (`unread_listed`).
  def shown_organisations
    chosen = Lalabase::Uuid.dashed(params[:org].to_s)
    chosen ? @inbox_organisations.select { |organisation| organisation[:id] == chosen } : @inbox_organisations
  end

  # The dimensions of the list. No project: a project belongs to one organisation,
  # and the list narrows to an organisation first (`org`).
  def filter_params
    params.permit(:search, :event_type, :view_mode, :page, :period, :org, state_filters: [])
  end
end
