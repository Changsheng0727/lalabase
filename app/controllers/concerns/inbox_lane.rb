# frozen_string_literal: true

# The lane of an inbox: what the chosen notification is about, beside the list, for the
# inbox of one organisation (Organisations::NotificationsController) and for the inbox
# above the organisations (AllInboxesController, which renders it inside the tenant of
# the row's organisation). One owner of what the lane loads and which partial draws it,
# so both pages show the same lane, whole (doc: cross_org_inbox_s3_plan.md §5.2).
# What a row opens is not decided here: Inbox::LaneKind answers it (a ticket inline, an
# object with a display of its own in a nested frame, a card for an event without one).
#
# A conversation is not shown in the lane of an inbox. Where conversations are switched on
# in an organisation they have a list with a lane of their own
# (Organisations::ConversationsController#index), and an inbox lists no row about one
# (Inbox::ListedElsewhere). An address of an inbox that still names one is a door to that
# list: a row about a conversation (?notification=), ?conversation=<id> and
# ?new=conversation, the form that starts one, as a bookmark or an open tab keeps them.
#   - A page is led to the list of the conversations, with what it named in the lane there
#     (#messages_door: the organisation of the inbox here; AllInboxesController finds the
#     organisation above them). The list state of the inbox does not travel: that list
#     has other filters.
#   - The frame of a lane and the answer of the search are never led on: a redirected
#     frame would draw the whole target page into the lane. The lane answers them as it
#     answers a row that does not exist (#load_inbox_pane_context).
#   - A row or a conversation the person does not read is found by neither, so no answer
#     names it: it gets what an id that names nothing gets.
# Where conversations are off the three name nothing, as before conversations existed
# (#lane_conversations_on?: the organisation of the inbox; above the organisations, the
# person).
#
# The list of an organisation's conversations has the same lane without the rows: it
# includes this module for the two loaders that need no notification
# (#load_conversation_lane_by_id, #load_compose_lane) and draws their states with the
# partials of this lane. #load_conversation_lane, the lane of a row about a conversation,
# has no caller that reaches it while such a row is listed elsewhere wherever it has a
# kind; it stays until the kinds of the lane are tidied up.
module InboxLane
  extend ActiveSupport::Concern

  # The state of the lane for each body Inbox::LaneKind names.
  LANE_STATES = { inline: :ticket, frame: :kind, card: :card }.freeze
  # The states in which the lane shows what the row is about, with the inbox's own head,
  # and the form that starts a conversation.
  LANE_SHOWN_STATES = (LANE_STATES.values + [:compose]).freeze
  # ?new= value of the lane that starts a conversation.
  NEW_CONVERSATION = 'conversation'
  # The lane of the list of the conversations themselves, the third place of the form.
  MESSAGES_LANE = 'messages'
  # The lane of a page above the organisations: the list of the conversations there
  # (AllConversationsController), where the form has "In". Until 2026-12-04 the inbox above the
  # organisations drew the form under the same word.
  ABOVE_LANE = 'above'
  # Where the form that starts a conversation stands in a lane (the hidden `lane` of the
  # form): the inbox of the organisation, a page above the organisations, or the list
  # of the organisation's conversations. The place decides where a refused form is drawn
  # again and which list a started conversation is shown in: the list above the
  # organisations for ABOVE_LANE, the organisation's own for the other two
  # (ConversationsController#after_start_path).
  COMPOSE_LANES = ['organisation', ABOVE_LANE, MESSAGES_LANE].freeze
  # The two of them that are the lane of a list of the conversations: there the form is
  # sent to the whole page, because a started conversation is a new row of that list
  # (organisations/conversations/_compose). The form of an inbox's lane, which only a tab
  # that was open before still holds, stays in the frame of its lane.
  LIST_LANES = [MESSAGES_LANE, ABOVE_LANE].freeze
  # What #messages_door_to takes in the place of an organisation for the list of the
  # conversations above them.
  ABOVE_ORGANISATIONS = :above_organisations

  # What the form in a lane draws (organisations/notifications/_pane_compose):
  #   organisation   the organisation it writes in, or nil while "In" is not chosen
  #   organisations  the choice of "In" above the organisations, nil inside one
  #   recipients, projects  of that organisation, nil when its frame loads them
  #   list           the list state of the inbox (the dimensions of the list), which travels
  #                  with the form so that a refused form drawn again carries it too; nil: the
  #                  list state of this request's address (InboxHelper#inbox_list_query)
  def self.compose_state(organisation:, lane:, recipients: nil, projects: nil, form: {}, error: nil, organisations: nil,
                         list: nil)
    { organisation: organisation, organisations: organisations, recipients: recipients, projects: projects,
      form: form || {}, error: error, lane: lane, list: list }
  end

  # The list state a form of a lane carries back (`list[...]`): the dimensions of the list
  # and, above the organisations, `org`; anything else is no list state.
  LIST_STATE_KEYS = %w[state view_mode search project_id event_type period org].freeze
  def self.list_state(raw)
    return {} unless raw.respond_to?(:permit)

    Inbox::MasterListPresenter.clean_filters(raw.permit(*LIST_STATE_KEYS, state_filters: []).to_h).compact_blank
  end

  included do
    helper_method :inbox_pane_partial, :inbox_lane_frame_path
  end

  private

  # Inbox pane loader: reads params[:notification], finds the notification through the
  # policy scope, asks Inbox::LaneKind what it opens and sets @selected_notification,
  # @lane_kind, @project, @pane_state, @new_activities, @lane_row_bundle,
  # @lane_bundle_unread (and @ticket for a ticket). States:
  #   :ticket        a ticket, rendered inline
  #   :kind          an object with a display of its own, in a nested frame
  #   :card          an event without a display, or one whose object is gone
  #   :unauthorized  the object's own policy refuses
  #   :non_ticket    a subject the lane does not know: a notice with a link
  #   :compose       the form that starts a conversation (?new=conversation)
  #   :missing       no such row for this person, or no such conversation for them
  def load_inbox_pane_context
    @pane_state = :missing
    # Without a row the address names a conversation or the form that starts one
    # (#inbox_lane_requested?). An inbox shows neither: a page was led to the list of the
    # conversations before (#messages_door), a frame gets the missing lane.
    return if params[:notification].blank?

    # Through the policy scope (Notification.accessible_for): a row the person may
    # not see, a ticket of a lost area say, is no row to select.
    notification = requested_lane_row
    return unless notification
    # Nor is a row that is listed in a place of its own here (a row about a conversation
    # where conversations are on): it is no row of this inbox, and its lane is the one of
    # a row that does not exist.
    return if Inbox::ListedElsewhere.row?(notification)

    @selected_notification = notification
    @lane_kind = Inbox::LaneKind.for(notification)

    # A subject without an entry keeps navigating to its full view.
    unless @lane_kind
      @pane_state = :non_ticket
      return
    end
    return load_conversation_lane if @lane_kind.conversation?

    @ticket = @lane_kind.target if @lane_kind.body == :inline
    @project = @lane_kind.project
    return unless @project
    return unless lane_object_allowed?

    # "What was new" block: the unread notifications of this subject are
    # exactly what the user has not yet seen. Loaded NOW —
    # i.e. before the 5s cascade sets them to read — and then remains
    # as a snapshot in the pane (the mark-read stream swaps only
    # pills + master, not the pane). No separate last_visit tracking
    # needed: the unread state IS the "since-last-visit" information.
    # The subject is the selected notification's own (the ticket, or the project
    # with all its events: a row about a project is a bundle of unlike events).
    # Through the policy scope, the inbox rule (spec/architecture/notification_read_guard_spec.rb):
    # an event of an area the person may not read is no line here. Newest event
    # first by when it happened, the time each line prints, not by when its row
    # reached the inbox (a row the fanout wrote late would stand above later events).
    @new_activities = lane_rows
                      .channel_in_app
                      .where(notifiable_type: notification.notifiable_type, notifiable_id: notification.notifiable_id)
                      .unread
                      .includes(:actor)
                      .by_happened_at
    @lane_row_bundle, @lane_bundle_unread = lane_row_bundle(notification)

    # DELIBERATELY no more immediate mark_as_read — the user should be able to
    # glance briefly before the status is committed. A Stimulus
    # controller in the pane (see pane_mark_read_delay_controller.js) fires
    # a PATCH /mark_read after ~5s, if the notification is still open.
    @pane_state = LANE_STATES.fetch(@lane_kind.body)
  end

  # Whether the address names a lane at all: a row, or (switched on) one of the two the
  # inbox used to show without a row, a conversation and the form that starts one.
  def inbox_lane_requested?
    params[:notification].present? || conversation_lane_param? || compose_lane_param?
  end

  # The door of a page of the inbox of an organisation: the address in the list of the
  # conversations of this organisation for what the page's address names (a row about a
  # conversation that is listed there, a conversation, the form), or nil when it names
  # none of them, when the person does not read what it names, and for every request
  # that is no page (ApplicationController#full_page_request?). In the order of the lane:
  # a row first, then a conversation, then the form. The row comes through the policy
  # scope and the conversation through the read rule, so an id that is not the person's
  # yields no address. Nothing is read on the way: the page there books the read of what
  # it showed. AllInboxesController answers the same question above the organisations.
  def messages_door
    return unless full_page_request?

    if params[:notification].present?
      row = requested_lane_row
      messages_door_to(conversation: row.notifiable_id) if row && Inbox::ListedElsewhere.row?(row)
    elsif conversation_lane_param?
      conversation = policy_scope(Conversation).find_by(id: params[:conversation])
      messages_door_to(conversation: conversation.id) if conversation
    elsif compose_lane_param?
      messages_door_to(new: NEW_CONVERSATION)
    end
  end

  # The list of the conversations of an organisation with one lane named: the one builder
  # of a door's address. Of the address the request came with only the viewport travels
  # (a phone says so there, and the list leads a phone on to the page of the conversation
  # or of the form). A door that swallowed the word would show the wide page first, and
  # the switch of that page reloads the address that still stands in the bar, without end
  # (Organisations::NotificationsController#append_notification_redirect_params tells
  # that story). No list state: that list has other filters.
  #
  # ABOVE_ORGANISATIONS in the place of the organisation names the list above them
  # (GET /conversations), where the door of the inbox above the organisations leads a
  # person that page exists for.
  def messages_door_to(organisation = current_organisation, **lane)
    lane[:viewport] = params[:viewport] if ViewportSwitchable::VIEWPORT_MODES.include?(params[:viewport])
    return all_conversations_path(**lane) if organisation == ABOVE_ORGANISATIONS

    organisation_conversations_path(organisation, **lane)
  end

  # The row ?notification= names, through the policy scope, read once for the door of a
  # page and for the loader of the lane.
  def requested_lane_row
    return @requested_lane_row if defined?(@requested_lane_row)

    @requested_lane_row = lane_rows.find_by(id: params[:notification])
  end

  # The parameter is read first: an address without it asks no switch.
  def conversation_lane_param?
    params[:conversation].is_a?(String) && params[:conversation].present? && lane_conversations_on?
  end

  def compose_lane_param?
    params[:new] == NEW_CONVERSATION && lane_conversations_on?
  end

  # Whether conversations are on where the lane stands: in the inbox of one organisation,
  # that organisation's switch (Conversations.enabled_in?). The inbox above the
  # organisations asks the person instead (AllInboxesController#lane_conversations_on?);
  # what it opens there it finds through the organisations that are on.
  def lane_conversations_on?
    Conversations.enabled_in?(current_organisation)
  end

  # The conversation of a row, found through the read rule under the lane's organisation:
  # a participation that ended, a deactivated membership or a conversation of somebody
  # else leave the lane missing, whatever the row names. No "what was new" block: a
  # conversation has no activities, and its own page says what is new. The bundle the
  # list draws for the row is kept, so the redrawn row keeps its look.
  # Not reached while a row about a conversation is listed elsewhere wherever it has a
  # kind (#load_inbox_pane_context answers the missing lane first).
  def load_conversation_lane
    conversation = policy_scope(Conversation).find_by(id: @lane_kind.conversation_id)
    return unless conversation

    @lane_kind.resolve!(conversation)
    return unless lane_object_allowed?

    @lane_row_bundle, @lane_bundle_unread = lane_row_bundle(@selected_notification)
    @pane_state = :kind
  end

  # ?conversation=<id>: the person's own conversation without a row (a starter has none
  # until somebody answers), through the same rule.
  def load_conversation_lane_by_id
    conversation = policy_scope(Conversation).find_by(id: params[:conversation])
    return unless conversation

    @lane_kind = Inbox::LaneKind.for_conversation(conversation)
    return unless lane_object_allowed?

    @pane_state = :kind
  end

  # The kind of a row whose head is drawn again after an action on it (the answer of a
  # row action, in the tenant of the row). A conversation is linked to only once it was
  # found through the read rule; one the person no longer reads has no head to redraw.
  def lane_kind_for_head(notification)
    kind = Inbox::LaneKind.for(notification)
    return kind unless kind&.conversation?

    conversation = policy_scope(Conversation).find_by(id: kind.conversation_id)
    kind.resolve!(conversation) if conversation
  end

  # ?new=conversation inside an organisation: the form, for a person who may start one,
  # "In" this organisation, its recipients drawn at once. lane: the place the form stands
  # in (COMPOSE_LANES), the inbox of the organisation unless the caller is another. list:
  # the list state the form carries back (InboxLane.compose_state), {} for a place whose
  # address keeps none.
  def load_compose_lane(lane: 'organisation', list: nil)
    return unless policy(Conversation).create?

    @compose = InboxLane.compose_state(
      organisation: current_organisation, lane: lane, list: list,
      recipients: Conversations::Recipients.for(user: current_user, organisation: current_organisation)
                                           .includes(avatar_attachment: :blob)
                                           .order(:first_name, :last_name, :id).to_a,
      projects: policy_scope(Project).active.order(:name).to_a
    )
    @pane_state = :compose
  end

  # The person's notifications in this organisation, through the policy scope: the one
  # relation every read of the lane starts from.
  def lane_rows
    policy_scope(current_user.notifications).for_current_tenant_user(current_user)
  end

  # [size, unread?] of the bundle the list of this request draws for the open row (the
  # list state travels in the lane's address, and the including controller names it as
  # filter_params). The lane redraws that row, and the row decides its title by the
  # size: a row for one event of a project shows the object's title, a bundle the
  # project's name. unread? decides the read timer of a read open row (the pane). Asked
  # of the list's own presenter, so both draw the same row: through the seam of the
  # list, which leaves out a row that is listed elsewhere in this organisation
  # (Inbox::ListedElsewhere). Such a row has no bundle in the list: size 1, nothing unread.
  def lane_row_bundle(notification)
    filters = Inbox::MasterListPresenter.clean_filters(filter_params.to_h)
    rows = Inbox::MasterListPresenter.narrow(lane_rows.channel_in_app, filters, time_zone: current_user.time_zone,
                                                                                listed_elsewhere_in: listed_elsewhere_here)
    [Inbox::MasterListPresenter.bundle_size(notification, scope: rows, params: filters),
     Inbox::MasterListPresenter.bundle_unread?(notification, scope: rows, params: filters)]
  end

  # What the seam of the list takes for the organisation this request works in (the
  # lane's, above the organisations too): its id while a row about a conversation is
  # listed in a place of its own there, else nothing. The inbox of an organisation asks
  # the same for its list, its numbers and its actions on everything. Reads no row.
  def listed_elsewhere_here
    Inbox::ListedElsewhere.organisation_ids(organisations: [current_organisation].compact)
  end

  # The object's own policy, asked before anything of it is drawn: the ticket the inbox
  # renders, and the object whose frame the lane will load (its controller asks again).
  # A card draws nothing of an object: it shows what the row already shows.
  def lane_object_allowed?
    return true if @lane_kind.body == :card

    authorize @lane_kind.target, :show?
    true
  rescue Pundit::NotAuthorizedError
    @pane_state = :unauthorized
    false
  end

  # Called only by the authorized pane. A preview belongs to its document, never
  # to a version named independently by the address. A removed/foreign version
  # falls back to the document, as on the knowledge page.
  def inbox_lane_frame_path
    target = @lane_kind.target
    preview = params[KnowledgeFilterHelper::PREVIEW_PARAM]
    if target.is_a?(Document) && preview.is_a?(String)
      version = target.document_versions.find_by(id: preview)
      if version
        return preview_organisation_project_document_path(
          target.organisation_id, target.project_id, target,
          version_id: version.id, frame: 'content', frame_id: Inbox::ObjectFrame::FRAME_ID
        )
      end
    end

    @lane_kind.frame_path
  end

  def inbox_pane_partial
    case @pane_state
    when :compose then 'organisations/notifications/pane_compose'
    when :settings then 'organisations/notifications/pane_settings'
    when *LANE_SHOWN_STATES then 'organisations/notifications/pane'
    when :unauthorized  then 'organisations/notifications/pane_unauthorized'
    when :non_ticket    then 'organisations/notifications/pane_non_ticket'
    else                     'organisations/notifications/pane_missing'
    end
  end
end
