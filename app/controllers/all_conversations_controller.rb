# frozen_string_literal: true

# The conversations above the organisations ("Alle Nachrichten", GET /conversations): the
# list of an organisation's conversations with a wider reach, for a person with several
# organisations. One list over every organisation of theirs in which conversations are
# on, the newest post first, each row naming its organisation, and a conversation or the
# form that starts one in the lane beside it. The shape, the rows and the lane are those
# of Organisations::ConversationsController#index: the same list, not a second one.
#
# Whom the page exists for: somebody with two or more active organisations, conversations
# on in at least one of them (Conversations.organisations_for). Where conversations are
# on in none of them, or the person has no active organisation, the address does not
# exist (404). A person with one organisation has nothing above it and is led to the list
# of that organisation, with what the address named.
#
# Runs WITHOUT a tenant, like the inbox and the people above the organisations, and never
# sets the session's organisation: a row of organisation B must not move the organisation
# another tab works in. `org` (one organisation of the list) is therefore not called
# organisation_id, the name ApplicationController reads the tenant from.
#
# Who reads is the read rule and nothing else. The rows come from
# Conversations::AcrossOrganisations: per organisation under its own tenant, through the
# rule, as plain values. The lane is the one exception to "without a tenant": the frame
# of the lane asks this same address, and its answer is drawn inside the organisation the
# person reads the conversation in (Conversations::Locate, LaneAboveOrganisations), found
# through the rule again. An id that names nothing the person reads in an organisation
# that is on (unknown, somebody else's, a participation that ended, an organisation that
# is off, malformed) is ONE answer, the lane that says so: never a 403, never a title,
# never the name of an organisation.
#
# Nothing is written here. The form in the lane posts to the route of the organisation
# chosen in "In" (Organisations::ConversationsController#create, lane `above`), as a form
# of the whole page: its answer leads back to this address, the list with the new
# conversation open, or puts the refused form back into the lane by a stream. A reply
# and a read go to the routes of the conversation's organisation. None of them moves the
# session.
#
# `org` narrows the list to one organisation, and everything the address names is asked
# inside that narrowing: one that names no organisation of the list (it was switched off,
# the person left it) answers 404 for the page and the list, and the missing lane for the
# lane. A form is never opened in another organisation than the one the list shows.
#
# The open list follows what is written without a stream, as the list of an organisation
# does: it asks this address with live=1 and gets the list alone
# (conversation-list-live). No count of the navigation says when, above the
# organisations: it asks when the tab is looked at again and after what the reader wrote
# in the lane.
#
# ⚠️ Everything a row shows is a plain value the read handed out. The views run after it,
# without a tenant: a tenanted model read there raises NoTenantSet.
class AllConversationsController < ApplicationController
  include Pageable
  include ViewportSwitchable
  include LaneAboveOrganisations
  include ReaderTimeZone

  skip_before_action :load_tenant_from_session

  # The refetch of the open list (GET ?live=1) is the page's, not the person's: it keeps
  # no session alive, says nobody was here and stores no page size its address names
  # (Organisations::ConversationsController tells why, for the list of an organisation).
  prepend_before_action :leave_session_untouched, if: :list_live?
  skip_before_action :touch_last_seen, if: :list_live?
  skip_before_action :update_items_per_page_from_params, if: :list_live?

  before_action :require_conversations
  before_action :set_viewport_mode

  # `org` names no organisation the list can show: one that is off, one the person left,
  # a foreign or missing one and a malformed id answer alike, as an address that does
  # not exist (#require_conversations). Raised and not answered with a bare status: the
  # open list leaves the page when its rows are gone (conversation-list-live visits the
  # address), and that visit has to show the page of a 404, not an empty one.
  rescue_from Conversations::AcrossOrganisations::UnknownOrganisation do
    raise ActionController::RoutingError, 'Not Found'
  end

  LANE = 'organisations/conversations/lane'
  LANE_EMPTY = 'organisations/conversations/lane_empty'
  # The lane's answer for every conversation it does not show.
  LANE_MISSING = 'organisations/conversations/lane_missing'
  LANE_COMPOSE = 'organisations/notifications/pane_compose'

  helper_method :compose_organisation

  def index
    return redirect_to(single_list_path) if single_list_path
    return render_list_alone if list_live?
    return render_lane_alone if lane_alone?

    page = phone_lane_page
    return redirect_to(page) if page

    load_list
    # With a lane named the lane is drawn open and its frame loads this same address by
    # a request of its own: the page reads no conversation and keeps having no
    # organisation, the lane request has one.
    @lane_address = request.fullpath if lane_named? && @viewport_mode != 'mobile'
  end

  private

  # This page is the one above the organisations, whatever organisation its lane renders
  # in (ConversationsHelper#conversation_list_above? asks this).
  def page_above_organisations?
    true
  end

  # Conversations are on in none of the person's active organisations, or they have
  # none: the address does not exist, for the page, the lane and the refetch alike. Asked
  # of the organisations and not of the switch alone (Conversations.enabled_for?): the
  # switch of the instance says "on in every organisation", also to a person who has none.
  def require_conversations
    raise ActionController::RoutingError, 'Not Found' if writable_organisations.empty?
  end

  # With one organisation there is nothing above it: the list of its conversations, with
  # the lane and the view ("Archiviert") the address named and nothing else of it (that
  # list has no `org`, and its pages are other pages). Conversations are on there:
  # #require_conversations asked the person, and this is their one organisation. A frame
  # is led on as well: the lane of a tab that was open before follows the answer of its
  # form here, and the list there has a lane of the same frame.
  def single_list_path
    return @single_list_path if defined?(@single_list_path)

    organisations = current_user.active_organisations.limit(2).to_a
    @single_list_path = (messages_door_to(organisations.first, **named_lane, **archived_view) if organisations.one?)
  end

  # The view of the list the address names ("Archiviert"), kept on the way to the
  # list of the one organisation.
  def archived_view
    return {} unless ConversationsHelper.archived_list?(request)

    { ConversationsHelper::ARCHIVED_PARAM.to_sym => ConversationsHelper::ARCHIVED_VALUE }
  end

  # The lane the address names, in the words of the list of an organisation.
  def named_lane
    if conversation_lane_param?
      { conversation: params[:conversation] }
    elsif compose_lane_param?
      { new: NEW_CONVERSATION }
    else
      {}
    end
  end

  def lane_named?
    named_lane.any?
  end

  # The frame of the lane asked: the answer is the lane alone.
  def lane_alone?
    turbo_frame_request_id == ConversationsHelper::LIST_LANE_FRAME_ID
  end

  def render_lane_alone
    return render(partial: LANE_MISSING, layout: false) if narrowing_unknown?

    if conversation_lane_param?
      render_conversation_lane
    elsif compose_lane_param?
      render_compose_lane
    else
      render partial: LANE_EMPTY, layout: false
    end
  end

  # The conversation ?conversation= names, in the organisation the person reads it in:
  # found through the read rule per organisation (Conversations::Locate), and through it
  # again under that organisation's tenant by the loader of the lane. Everything that is
  # not found gets the missing lane, drawn outside any organisation: one body, whatever
  # the id named.
  def render_conversation_lane
    organisation = conversation_lane_organisation
    shown = organisation && in_lane_organisation(organisation) do
      @pane_state = :missing
      load_conversation_lane_by_id
      next false unless @pane_state == :kind

      render partial: LANE, locals: { kind: @lane_kind, eyebrow: organisation.name }, layout: false
      true
    end
    render(partial: LANE_MISSING, layout: false) unless shown
  end

  # The form that starts a conversation, above the organisations. "In" offers the
  # organisations in which conversations are on and is chosen only where the page says
  # so (#compose_organisation), never guessed; the recipients load from the organisation
  # once it is chosen. The form carries the narrowing of the list, so the conversation it
  # starts is shown in the list as it stood.
  def render_compose_lane
    return render(partial: LANE_MISSING, layout: false) if writable_organisations.empty?

    narrowed = narrowed_organisation
    @compose = InboxLane.compose_state(organisation: compose_organisation, lane: ABOVE_LANE,
                                       organisations: (writable_organisations if writable_organisations.size > 1),
                                       list: narrowed ? { 'org' => narrowed.id } : {})
    render partial: LANE_COMPOSE, layout: false
  end

  # The organisation a new conversation is written in where that is clear without a
  # choice: the only one that is on, or the one the list is narrowed to. nil while the
  # person has to choose. The form in the lane and the "+" of a phone ask.
  def compose_organisation
    writable_organisations.one? ? writable_organisations.first : narrowed_organisation
  end

  # The organisations the person may write in from here: their active ones in which
  # conversations are on (Conversations.organisations_for). Read once per request.
  def writable_organisations
    @writable_organisations ||= Conversations.organisations_for(current_user).to_a
  end

  # The organisation `org` names among them, nil for anything else.
  def narrowed_organisation
    chosen = Lalabase::Uuid.dashed(params[:org]) if params[:org].is_a?(String)
    writable_organisations.find { |organisation| organisation.id == chosen } if chosen
  end

  # `org` names something, and no organisation of the list: the rule of the list
  # (Conversations::AcrossOrganisations#narrowed, where an empty `org` is no filter),
  # asked here for the lane and the way on for a phone, which are answered before the list
  # is read. Until 2026-12-05 they did not ask: a tab narrowed to an organisation that
  # was switched off meanwhile opened the form in the one organisation that was left.
  def narrowing_unknown?
    named = params[:org]
    !(named.nil? || named == '') && narrowed_organisation.nil?
  end

  # A phone has no lane. An address that names one leads on: to the page of the
  # conversation in its organisation, or to the page of the form where the organisation
  # to write in is clear. A conversation the reader does not read and a form without an
  # organisation lead nowhere; the list is drawn.
  def phone_lane_page
    return unless @viewport_mode == 'mobile'
    # No way on inside a narrowing that names nothing: the list answers 404.
    return if narrowing_unknown?

    if conversation_lane_param?
      organisation = conversation_lane_organisation
      id = Lalabase::Uuid.dashed(params[:conversation])
      organisation_conversation_path(organisation, id, viewport: 'mobile') if organisation && id
    elsif compose_lane_param? && compose_organisation
      new_organisation_conversation_path(compose_organisation)
    end
  end

  # The list alone, for the page that asked for its rows again by itself: the one element
  # the page draws them in. No layout and no lane: the lane is not asked about, so a
  # conversation named beside live=1 is looked up nowhere.
  def render_list_alone
    load_list
    render partial: 'all_conversations/list', formats: [:html], layout: false,
           locals: { conversations: @conversations, viewport_mode: @viewport_mode, open: nil }
  end

  # The rows of the page, read per organisation under its own tenant and handed out as
  # plain values (Conversations::AcrossOrganisations). Its page is the list's own: the
  # pagination bar reads it as it reads every list's. "Alle" leaves out what the
  # person archived, "Archiviert" (?archived=1) lists that alone.
  def load_list
    @conversations = Conversations::AcrossOrganisations.call(user: current_user, org: params[:org],
                                                             page: params.permit(:page)[:page], per_page: items_per_page,
                                                             archived: ConversationsHelper.archived_list?(request))
    @pagy = @conversations.page
  end

  def list_live?
    Rack::Attack.conversation_list_live?(request)
  end

  def leave_session_untouched
    request.env['devise.skip_trackable'] = true
  end
end
