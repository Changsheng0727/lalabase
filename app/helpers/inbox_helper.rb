# frozen_string_literal: true

# Addresses and labels of the inbox list head (organisations/notifications).
# A link of the head changes one dimension of the list and keeps the others;
# it never carries the open notification or a page number along. A list
# rendered by a stream answers an action address, not the inbox: it passes
# the list state it was given (query:) instead of the request's query.
module InboxHelper
  # The dimensions of the list, the only keys a link or a form of the head
  # carries along. An allowlist, not a denylist: a stray key of a hand-made
  # address (partial=, format=, or a name like submit= that would shadow a
  # method of the form it is written into) must not travel with the list.
  INBOX_LIST_PARAMS = %w[state_filters state view_mode search project_id event_type period].freeze
  # One organisation of the inbox above the organisations. It travels only
  # there: inside an organisation the address itself names it.
  INBOX_ORGANISATION_PARAM = 'org'
  # The routes of the row actions, by action: inside an organisation and above
  # the organisations (AllInboxesController::ROW_ACTIONS).
  INBOX_ROW_ACTION_ROUTES = {
    mark_read: { inside: :mark_read_organisation_notification_path, above: :all_inbox_mark_read_path },
    mark_unread: { inside: :mark_unread_organisation_notification_path, above: :all_inbox_mark_unread_path },
    archive: { inside: :archive_organisation_notification_path, above: :all_inbox_archive_path },
    unarchive: { inside: :unarchive_organisation_notification_path, above: :all_inbox_unarchive_path }
  }.freeze

  # The routes of the bulk bar, by action. Inside an organisation the routes
  # act on the whole inbox when no id is sent (the bar marks its requests with
  # selection=1); above the organisations they take a selection and nothing else
  # (AllInboxesController::SELECTION_ACTIONS).
  INBOX_BULK_ACTION_ROUTES = {
    mark_read: { inside: :mark_all_read_organisation_notifications_path, above: :all_inboxes_selection_mark_read_path },
    archive: { inside: :archive_all_organisation_notifications_path, above: :all_inboxes_selection_archive_path }
  }.freeze

  # The parameter that opens the settings in the lane of an organisation's inbox
  # (F56 of the Belegungstabelle), and its one value.
  INBOX_SETTINGS_PARAM = 'settings'
  INBOX_SETTINGS_VALUE = '1'

  # The sections of the table of events in the settings (organisations/notifications/_settings),
  # by their locale key, with the event types each shows. An event type the settings do not
  # offer (Notifications::Constants::PREFERENCE_HIDDEN_EVENT_TYPES) is left out where drawn.
  SETTINGS_GROUPS = {
    'projects_documents' => %w[document_added project_announcement],
    'system' => %w[system_message],
    'code_index' => %w[index_completed index_failed]
  }.freeze

  # The inbox of this organisation with the settings open in its lane: the list state of
  # this request (the search, the status view, the filters), so the list beside the lane
  # stays the one the person looks at. A request without a list state gets the view a bare
  # inbox opens with ("Alle").
  def inbox_settings_lane_path(query = nil)
    list = inbox_list_query(query)
    list['state_filters'] = Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all') if list.empty?
    organisation_notifications_path(current_organisation, list.merge(INBOX_SETTINGS_PARAM => INBOX_SETTINGS_VALUE))
  end

  # The list address with one status view: unread, all or archived.
  def inbox_status_view_url(view, query: nil)
    query = inbox_list_query(query).except('state', 'state_filters')
    query['state_filters'] = Inbox::MasterListPresenter::STATUS_VIEWS.fetch(view)
    inbox_list_url(query)
  end

  def inbox_view_mode_url(mode)
    inbox_list_url(inbox_list_query.merge('view_mode' => mode))
  end

  # The list address without search, project and type: the status view stays.
  def inbox_reset_narrowing_url(query: nil)
    inbox_list_url(inbox_list_query(query).except('search', 'project_id', 'event_type', 'period',
                                                  INBOX_ORGANISATION_PARAM))
  end

  # The list address with one notification open in the lane.
  def inbox_notification_url(notification, query: nil)
    inbox_list_url(inbox_list_query(query).merge('notification' => notification.id))
  end

  # Whether the inbox draws what belongs to conversations (the lane's redraw after a read,
  # the form, the guard of a draft). Switched off, the page is drawn as before them. Inside
  # an organisation: its switch (Conversations.enabled_in?, the instance switch or its own).
  # Above the organisations: the person (#inbox_conversations_for_viewer?).
  def inbox_conversations_on?
    return inbox_conversations_for_viewer? if inbox_above_organisations?

    Conversations.enabled_in?(current_organisation)
  end

  # Whether the person who looks has conversations anywhere: the instance switch, or one of
  # their active organisations switched on (Conversations.enabled_for?). Asked once per
  # page. The kind icon of every row follows it, in both inboxes, so a person in an
  # organisation that is on and one that is not sees one look of the list. Memoised on the
  # view, which lives for one response (the false answer in an array, as
  # PeopleHelper#people_takeover_target? keeps it).
  def inbox_conversations_for_viewer?
    (@inbox_conversations_for_viewer ||= [Conversations.enabled_for?(current_user)]).first
  end

  # The lane of a conversation without a row (?conversation=) and the form that starts one
  # (?new=conversation) stay in the address the search writes, as ?notification= does.
  # Switched off they are no lane, and nothing carries them.
  def inbox_conversation_lane_fields
    return unless inbox_conversations_on?

    conversation = params[:conversation]
    safe_join([
      (hidden_field_tag(:conversation, conversation, id: nil) if conversation.is_a?(String) && conversation.present?),
      (hidden_field_tag(:new, InboxLane::NEW_CONVERSATION, id: nil) if params[:new] == InboxLane::NEW_CONVERSATION)
    ].compact)
  end

  # The settings open in the lane (?settings=1) stay open through the search, like an
  # open row (the search form's hidden fields). Only inside an organisation.
  def inbox_settings_lane_field
    return if inbox_above_organisations?
    return unless params[INBOX_SETTINGS_PARAM] == INBOX_SETTINGS_VALUE

    hidden_field_tag(INBOX_SETTINGS_PARAM, INBOX_SETTINGS_VALUE, id: nil)
  end

  # History restores the outer pane through the inbox's authorization, then its
  # inner frame loads the selected document version under the document policy.
  def inbox_lane_preview_url
    inbox_list_url('notification' => LaneHelper::SELECTION_PLACEHOLDER,
                   KnowledgeFilterHelper::PREVIEW_PARAM => LaneHelper::PREVIEW_PLACEHOLDER)
  end

  # The type filter has no control of its own any more: an old address or a
  # link from elsewhere sets it. The type that narrows the list now, or nil;
  # the head shows it as a chip that removes it.
  def inbox_event_type_filter
    inbox_list_query['event_type'].presence
  end

  # The type as a noun ("Erwähnung"), from the model's own words
  # (activerecord.enums). The row's event_short is a verb phrase ("hat dich
  # erwähnt") and reads wrong behind "Typ:".
  def inbox_event_type_label(event_type)
    t("activerecord.enums.notification.event_type.#{event_type}", default: event_type.to_s.humanize)
  end

  def inbox_without_event_type_url
    inbox_list_url(inbox_list_query.except('event_type'))
  end

  # The rest of the list state as hidden fields of a head form, so that the
  # search keeps the status view and the project keeps the search.
  def inbox_hidden_query_fields(except:)
    fields = inbox_list_query.except(*except).flat_map do |key, value|
      case value
      when Array then value.grep(String).map { |item| hidden_field_tag("#{key}[]", item, id: nil) }
      when String then [hidden_field_tag(key, value, id: nil)]
      else [] # a nested hash from a hand-made address is no list state
      end
    end
    safe_join(fields)
  end

  # The inbox above the organisations (AllInboxesController) and the inbox of one
  # organisation render the same list and the same lane. What differs (where the
  # list lives, whether a row names its organisation, where the lane's actions
  # lead) hangs on this one question, which the controller answers about its page
  # (ApplicationController#page_above_organisations?). Not "no organisation is
  # set": the lane above renders inside the organisation of its ticket.
  def inbox_above_organisations?
    page_above_organisations?
  end

  # Where the list lives: the address its links, forms and paging lead to.
  def inbox_list_path
    inbox_above_organisations? ? all_inboxes_path : organisation_notifications_path(current_organisation)
  end

  # The address of an action on a row ("···" menu, head of the lane):
  # mark_read, mark_unread, archive, unarchive. Above the organisations the
  # action has an address of its own, and it carries the list state, which the
  # answer redraws the list from; from the head of the lane also the open row
  # (open:, its answer then swaps the lane's head) and for the lane's 5 s timer
  # quiet: (no toast). Inside an organisation the answer reads that state from
  # the page's address (the referrer), as before.
  def inbox_row_action_path(action, notification, query: nil, open: false, quiet: false)
    route = INBOX_ROW_ACTION_ROUTES.fetch(action)
    if inbox_above_organisations?
      list = inbox_list_query_with_page(query)
      list['notification'] = notification.id if open
      list['quiet'] = '1' if quiet
      public_send(route.fetch(:above), notification, list)
    else
      public_send(route.fetch(:inside), current_organisation, notification)
    end
  end

  # The address of an action of the bulk bar: mark_read, archive. Above the
  # organisations it carries the list state as a row action does. The bar lies
  # outside the list and the frame a search reloads, so the form takes the
  # state again from the page's address when it leaves
  # (inbox_bulk_select_controller); what is written here is the first draw.
  def inbox_bulk_action_path(action)
    route = INBOX_BULK_ACTION_ROUTES.fetch(action)
    if inbox_above_organisations?
      public_send(route.fetch(:above), inbox_list_query_with_page)
    else
      public_send(route.fetch(:inside), current_organisation)
    end
  end

  # An organisation in the select of the inbox above the organisations: its
  # name, with the number of unread rows the list shows once it is narrowed to
  # that organisation, while there is one ("Muster GmbH (3)"). That is
  # `unread_listed` (Notifications::InboxQuery#unread_per_organisation), not the
  # number of the sidebar's level row, which counts the messages too.
  def inbox_organisation_option(organisation)
    return organisation[:name] unless organisation[:unread_listed].positive?

    "#{organisation[:name]} (#{organisation[:unread_listed]})"
  end

  def inbox_period_label(period)
    t("views.organisations.notifications.periods.#{period}")
  end

  # The words of the lane that name what it shows (Inbox::LaneKind#type_key, one of a
  # closed list): the head's link to the full view and the title of the refusal. The
  # ticket keeps the texts it had.
  def inbox_lane_full_view_label(kind)
    return t('views.organisations.notifications.pane.open_full_view') if kind.type_key == 'ticket'

    t("views.organisations.notifications.pane.open_full_view_of.#{kind.type_key}")
  end

  def inbox_lane_unauthorized_title(kind)
    type = kind&.type_key
    return t('views.organisations.notifications.pane.unauthorized_title') if type.nil? || type == 'ticket'

    t("views.organisations.notifications.pane.unauthorized_title_of.#{type}")
  end

  private

  # A type that does not exist is no filter (the controller reads it the
  # same way), so it does not travel either.
  def inbox_list_query(query = nil)
    keys = inbox_above_organisations? ? INBOX_LIST_PARAMS + [INBOX_ORGANISATION_PARAM] : INBOX_LIST_PARAMS
    list = (query || request.query_parameters).to_h.deep_stringify_keys.slice(*keys)
    list.delete('event_type') unless Notification.event_types.key?(list['event_type'])
    list
  end

  # The list state an action above the organisations carries: the dimensions
  # of the list and the page it stands on.
  def inbox_list_query_with_page(query = nil)
    list = inbox_list_query(query)
    page = (query || request.query_parameters).to_h.stringify_keys['page'].to_s.to_i
    list['page'] = page if page > 1
    list
  end

  def inbox_list_url(query)
    query.present? ? "#{inbox_list_path}?#{query.to_query}" : inbox_list_path
  end
end
