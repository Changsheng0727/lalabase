# frozen_string_literal: true

class Organisations::NotificationsController < Organisations::BaseController
  # The lane (the ticket of ?notification= beside the list) is InboxLane's, shared
  # with the inbox above the organisations (AllInboxesController).
  include InboxLane

  # Allowed values for the viewport param (see TicketsController#set_viewport_mode).
  # Whitelist, because the value is reflected into a redirect URL.
  ALLOWED_VIEWPORT_MODES = %w[desktop mobile].freeze

  before_action :set_notification, only: %i[show update destroy mark_read mark_unread archive unarchive mark_group_read activities row]
  before_action :set_notification_for_open, only: [:open]

  def index
    # Default selection on the "bare" /inbox call: the "Alle" view, unread
    # and read (user, 2026-11-10; it was "Ungelesen" before). As soon as any
    # query param is present (even an empty state_filters[]), we respect the
    # explicit user choice.
    if request.query_string.blank?
      skip_policy_scope # Pundit after_action: no scoping needed for redirect.
      return redirect_to organisation_notifications_path(
        current_organisation, state_filters: Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all')
      )
    end

    # A page whose address still names a conversation or the form that starts one
    # (an old bookmark, an open tab) is led to the list of the conversations, where
    # they are shown now (InboxLane#messages_door). Before the list is read: a
    # redirect lists nothing.
    if (door = messages_door)
      skip_policy_scope
      return redirect_to(door, status: :see_other)
    end

    # List render logic (filter + pagination + grouping + empty state)
    # encapsulated in the MasterListPresenter — same code path as for
    # turbo_stream refreshes after state changes.
    @presenter = build_master_list_presenter
    @notifications             = @presenter.notifications
    @grouped_notifications     = @presenter.grouped_notifications
    @pagy                      = @presenter.pagy
    @total_notifications_count = @presenter.total_count

    @unread_count = list_unread_count
    @projects     = policy_scope(Project).includes(:organisation)

    # Inbox pane: with ?notification=:id the associated ticket is shown in the
    # pane. Sets @selected_notification, @ticket, @project as well as
    # @pane_state (InboxLane#load_inbox_pane_context names the states).
    if inbox_lane_requested?
      load_inbox_pane_context
    elsif settings_lane_requested?
      load_settings_lane
    end

    respond_to do |format|
      format.html do
        # Turbo Frame request for the pane: render only the pane content.
        if turbo_frame_request? && request.headers['Turbo-Frame'] == 'ticket_pane'
          render partial: inbox_pane_partial, layout: false
        else
          render :index
        end
      end
      format.json { render json: @notifications }
    end
  end

  # The list of the open row, drawn again, changing nothing. A lane that shows a
  # conversation asks for it once a read the reader did is booked (inbox-row-refresh).
  # No lane of this inbox opens a conversation any more (it stands in the list of the
  # conversations), so only a tab that was open before still asks. It gets the list as
  # it is now, without a row of the conversation, the count at "Ungelesen" and the head
  # of the lane with the row's state, as after the 5 s timer of another row (update).
  # Found through the policy scope like every action on a row; the list state travels in
  # the address (the page's, when the lane asks). A stream only. A door of the
  # conversations: switched off in this organisation it does not exist.
  def row
    authorize @notification, :show?
    return head(:not_found) unless Conversations.enabled_in?(current_organisation)

    @unread_count = list_unread_count
    @lane_kind = lane_kind_for_head(@notification)
    respond_to { |format| format.turbo_stream }
  end

  def show
    authorize @notification

    # A row about a conversation that has a place of its own leads there, as its
    # open address does, and is not read on the way.
    door = conversation_redirect_target(@notification) if Inbox::ListedElsewhere.row?(@notification)
    return redirect_to(door, allow_other_host: false, status: :see_other) if door

    # Mark as read when viewed, decided under the row lock (with_lock reloads the
    # row): an archive that committed after the lookup stays archived.
    @notification.with_lock { @notification.mark_as_read! } if @notification.unread? && !conversation_row?(@notification)

    # Redirect to the actual content if applicable
    if @notification.action_url.present?
      redirect_to @notification.action_url
    else
      render :show
    end
  end

  def open
    authorize @notification

    # Mark all related notifications as read (all channels - in_app and email).
    # This includes the current notification and any other notifications for the
    # same notifiable, ensuring that clicking an email link also marks the
    # corresponding in-app notification as read. Each marked notification gets
    # a BroadcastService update so the UI reflects the new state.
    # Not a row about a conversation: it is read only as far as its reader was
    # shown (Actors::MarkConversationRead), and this address shows no message.
    mark_notifications_for_notifiable(@notification, all_channels: true) unless conversation_row?(@notification)

    target_path = if conversation_row?(@notification)
                    conversation_redirect_target(@notification)
                  else
                    notification_redirect_target_with_params(@notification)
                  end

    # Use Turbo-compatible redirect with proper status
    # This ensures the page state is maintained during redirect
    redirect_to target_path, allow_other_host: false, status: :see_other
  end

  def update
    authorize @notification

    action_type = params[:action_type] || params.dig(:notification, :state)

    case action_type
    when 'read', 'mark_read'
      change_notification_state!('read')
      @unread_count = list_unread_count

      respond_to do |format|
        format.turbo_stream
        format.json { render json: { status: 'read', unread_count: @unread_count } }
      end
    when 'archive'
      change_notification_state!('archive')
      @unread_count = list_unread_count

      respond_to do |format|
        format.turbo_stream
        format.json { render json: { status: 'archived', unread_count: @unread_count } }
      end
    else
      respond_to do |format|
        format.turbo_stream { render turbo_stream: turbo_stream.replace('flash_messages', partial: 'shared/flash', locals: { flash: { alert: t('flash.notifications.invalid_action') } }) }
        format.json { render json: { error: 'Invalid action' }, status: :unprocessable_entity }
      end
    end
  end

  # Individual Actions (for member routes)
  def mark_read
    authorize @notification, :mark_read?
    # Bundling: one ticket = one inbox row. Reading cascades to ALL
    # notifications of this ticket — you look in once, everything done.
    change_notification_state!('read')
    @unread_count = list_unread_count
    @action_type = 'mark_read'
    setup_pane_vars_from_action_notification

    respond_to do |format|
      format.turbo_stream { render :update }
      format.json { render json: { status: 'read', unread_count: @unread_count } }
    end
  end

  def mark_unread
    authorize @notification, :mark_unread?
    change_notification_state!('unread')
    @unread_count = list_unread_count
    @action_type = 'mark_unread'
    setup_pane_vars_from_action_notification

    respond_to do |format|
      format.turbo_stream { render :update }
      format.json { render json: { status: 'unread', unread_count: @unread_count } }
    end
  end

  def archive
    authorize @notification, :archive?
    # Bundling: archiving applies to the whole ticket (all siblings).
    change_notification_state!('archive')
    @unread_count = list_unread_count
    @action_type = 'archive'
    setup_pane_vars_from_action_notification

    respond_to do |format|
      format.turbo_stream { render :update }
      format.json { render json: { status: 'archived', unread_count: @unread_count } }
    end
  end

  def unarchive
    # Reuse archive policy: whoever may archive may also bring it back out.
    authorize @notification, :archive?
    # Bundling: archiving took the whole ticket, so does the way back.
    change_notification_state!('unarchive')
    @unread_count = list_unread_count
    @action_type = 'unarchive'
    setup_pane_vars_from_action_notification

    respond_to do |format|
      format.html { redirect_back fallback_location: organisation_notifications_path(current_organisation) }
      format.turbo_stream { render :update }
      format.json { render json: { status: 'read', unread_count: @unread_count } }
    end
  end

  def stats
    authorize :notifications, :stats?

    # Optimized statistics query - single DB hit with conditional aggregation.
    # The numbers of the list of the notifications: without the rows that are
    # listed in a place of their own here.
    base_scope = listed_here(policy_scope(current_user.notifications).for_current_tenant_user(current_user).channel_in_app)

    stats_query = base_scope.group(
      "CASE
         WHEN state = 'archived' THEN 'archived'
         WHEN state = 'read' THEN 'read'
         WHEN state IN ('queued', 'sent', 'delivered') THEN 'unread'
         ELSE 'other'
       END",
      "CASE WHEN created_at > '#{7.days.ago.to_fs(:db)}' THEN 'recent' ELSE 'older' END"
    ).count

    # Parse results efficiently
    @stats = {
      total_count: base_scope.count,
      unread_count: stats_query.select { |k, _| k[0] == 'unread' }.values.sum,
      read_count: stats_query.select { |k, _| k[0] == 'read' }.values.sum,
      archived_count: stats_query.select { |k, _| k[0] == 'archived' }.values.sum,
      recent_count: stats_query.select { |k, _| k[1] == 'recent' }.values.sum
    }

    respond_to do |format|
      format.html { render :stats }
      format.json { render json: @stats }
    end
  end

  def destroy
    authorize @notification

    @notification.destroy
    redirect_to organisation_notifications_path(current_organisation),
                notice: t('flash.notifications.deleted')
  end

  def mark_all_read
    # Authorize bulk operation (Controller-level authorization)
    authorize :notifications, :mark_all_read?

    scope = policy_scope(current_user.notifications)
            .for_current_tenant_user(current_user)
            .channel_in_app
    scope = scope.where(notifiable_type: params[:notifiable_type], notifiable_id: params[:notifiable_id]) if params[:notifiable_type].present? && params[:notifiable_id].present?
    # Inbox bulk select: individual notification IDs (Gmail-style).
    selected_ids = Array(params[:ids]).reject(&:blank?)
    return refuse_empty_selection if empty_selection?(selected_ids)

    # Without ids "everything" is what the list of the notifications shows: a row
    # that is listed in a place of its own here stays unread (a message is read as
    # far as its reader was shown, on its own page). A selection names its rows.
    marked_count = if selected_ids.any?
                     change_selected_states!(scope, selected_ids, 'read')
                   else
                     listed_here(scope).unread.bulk_transition!(state: 'read', read_at: Time.current)
                   end

    @unread_count = list_unread_count
    @notifications = policy_scope(current_user.notifications)
                     .for_current_tenant_user(current_user)
                     .channel_in_app
                     .inbox
                     .includes(:actor, :notifiable, :organisation, :project)
                     .recent
                     .limit(10)

    respond_to do |format|
      format.turbo_stream
      format.html do
        redirect_to organisation_notifications_path(current_organisation),
                    notice: t('flash.notifications.marked_read', count: marked_count)
      end
      format.json { render json: { success: true, marked_count: marked_count, unread_count: 0 } }
    end
  end

  def archive_all
    # Authorize bulk operation (Controller-level authorization)
    authorize :notifications, :archive_all?

    begin
      # Archive all read notifications for current organisation
      scope = policy_scope(current_user.notifications)
              .for_current_tenant_user(current_user)
              .channel_in_app
      scope = scope.where(notifiable_type: params[:notifiable_type], notifiable_id: params[:notifiable_id]) if params[:notifiable_type].present? && params[:notifiable_id].present?
      # Inbox bulk select: individual notification IDs (Gmail-style).
      # If ids are given: archive the selected ones regardless of their
      # state (i.e. also unread), not only the already-read ones.
      selected_ids = Array(params[:ids]).reject(&:blank?)
      return refuse_empty_selection if empty_selection?(selected_ids)

      # Without ids: the read rows of the list of the notifications, as in mark_all_read.
      archived_count = if selected_ids.any?
                         change_selected_states!(scope, selected_ids, 'archive')
                       else
                         listed_here(scope).read.bulk_transition!(state: 'archived', archived_at: Time.current)
                       end

      # Refresh data for response (exclude archived)
      @notifications = policy_scope(current_user.notifications)
                       .for_current_tenant_user(current_user)
                       .channel_in_app
                       .inbox
                       .includes(:actor, :notifiable)
                       .recent
                       .limit(10)

      flash_message = "#{archived_count} notifications archived"
    rescue StandardError => e
      Rails.logger.error "Failed to archive notifications: #{e.message}"
      flash_message = 'Failed to archive notifications'

      respond_to do |format|
        format.html do
          redirect_to organisation_notifications_path(current_organisation),
                      alert: flash_message
        end
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            'flash_messages',
            partial: 'shared/flash',
            locals: { type: :alert, message: flash_message }
          ), status: :internal_server_error
        end
        format.json { render json: { error: flash_message }, status: :internal_server_error }
      end
      return
    end

    respond_to do |format|
      format.html do
        redirect_to organisation_notifications_path(current_organisation),
                    notice: flash_message
      end
      format.turbo_stream { render :archive_all }
      format.json do
        render json: {
          success: true,
          archived_count: archived_count,
          message: flash_message
        }
      end
    end
  end

  def ticket_exceptions
    authorize :notifications, :ticket_exceptions?

    # Load all of the user's ticket subscriptions in this organisation
    subscriptions = NotificationSubscription
                    .for_tickets
                    .for_user(current_user)
                    .includes(subscribable: :project)
                    .order(updated_at: :desc)

    # Ticket IDs for efficient batch checking (avoids N+1)
    ticket_ids = subscriptions.map(&:subscribable_id)
    assigned_ticket_ids = TicketAssignment.where(user: current_user, ticket_id: ticket_ids).pluck(:ticket_id).to_set
    created_ticket_ids = Ticket.where(id: ticket_ids, creator_id: current_user.id).pluck(:id).to_set
    auto_follow = current_user.ticket_auto_follow_created?

    # Determine exceptions:
    # 1. Muted → always an exception (explicit opt-out)
    # 2. Follow/Immediate → exception if auto_would_subscribe? would be false (manually followed)
    @exceptions = subscriptions.filter_map do |sub|
      ticket = sub.subscribable
      next unless ticket # Skip deleted tickets

      would_auto = assigned_ticket_ids.include?(sub.subscribable_id) ||
                   (created_ticket_ids.include?(sub.subscribable_id) && auto_follow)

      if sub.mode_mute?
        { subscription: sub, ticket: ticket, reason: :muted }
      elsif (sub.mode_follow? || sub.mode_immediate?) && !would_auto
        { subscription: sub, ticket: ticket, reason: :manual_follow }
      end
    end
  end

  def remove_ticket_exception
    authorize :notifications, :remove_ticket_exception?

    subscription = NotificationSubscription.find(params[:subscription_id])

    # Ensure that the subscription belongs to the current user
    if subscription.user_id != current_user.id
      redirect_to ticket_exceptions_organisation_notifications_path(current_organisation), alert: t('flash.notifications.no_permission')
      return
    end

    if subscription.mode_mute?
      # Lift mute → switch to follow
      subscription.update!(mode: 'follow')
      redirect_to ticket_exceptions_organisation_notifications_path(current_organisation),
                  notice: t('flash.notifications.unmuted')
    else
      # Remove manual follow → delete subscription
      subscription.destroy
      redirect_to ticket_exceptions_organisation_notifications_path(current_organisation),
                  notice: t('flash.notifications.exception_removed')
    end
  end

  # The settings on a page of their own: where there is no lane (a phone, a page
  # without JavaScript) and for the links of the mails (unsubscribe included). On a wide
  # screen the page hops into the lane of the inbox (inbox-settings-page). The same
  # sections as in the lane (_settings, F56 of the Belegungstabelle).
  #
  # The link behind "···" names the lane as its frame (_settings_link), for the guard of a
  # draft in the lane. Clicked before its script listens (a cold cache loads every controller
  # after the page shows), Turbo asks this page into the lane, where it has no frame: it is
  # told to visit the address in full instead (turbo-visit-control reload, as in
  # MeetingsOverviewController), and the page leads a wide screen into the lane.
  def preferences
    authorize :notifications, :preferences?
    return render html: helpers.tag.meta(name: 'turbo-visit-control', content: 'reload'), layout: false if turbo_frame_request?

    load_notification_settings
  end

  def update_preferences
    authorize :notifications, :update_preferences?

    success = true
    messages = []
    errors = []

    # 1. Handle ticket notification settings (new simple system)
    if params[:ticket_notifications].present?
      current_user.notification_settings.update(
        'on_status_change' => params.dig(:ticket_notifications, :on_status_change) == '1',
        'on_priority_change' => params.dig(:ticket_notifications, :on_priority_change) == '1',
        'on_comment' => params.dig(:ticket_notifications, :on_comment) == '1',
        'auto_follow_created' => params.dig(:ticket_notifications, :auto_follow_created) == '1'
      )
      messages << t('flash.notifications.ticket_settings_saved')
    end

    # The mail about new messages in a conversation: one answer for every
    # organisation of the person. The page sends its section with every save,
    # so only an answer that differs from the current one is written: a save of
    # another section stores no default as a choice and takes no stop of the mail
    # machinery away. A value that is no answer is ignored, and so is a section
    # that is no hash (dig would raise on a string).
    section = params[:conversation_notifications]
    conversation_mail = section[:mail] if section.is_a?(ActionController::Parameters)
    if User::NotificationSettings::CONVERSATION_MAIL_CHOICES.include?(conversation_mail) &&
       conversation_mail != current_user.notification_settings.conversation_mail
      result = Actors::SetConversationMail.call(current_user: current_user, choice: conversation_mail)
      if result.success?
        messages << t('flash.notifications.conversation_settings_saved')
      else
        success = false
        # :internal_error carries the exception's own text (BaseActor#handle_unexpected_error).
        errors << (result.code == :internal_error ? t('flash.notifications.conversation_settings_failed') : result.errors.to_sentence)
      end
    end

    # 2. Handle non-ticket preferences (existing system for project/document/system)
    if preference_update_params.present?
      submitted_scope = extract_submitted_scope_from_params
      result = Notifications::UpdatePreferencesService.call(
        user: current_user,
        organisation: current_organisation,
        preference_params: preference_update_params,
        submitted_scope: submitted_scope,
        full_matrix: false
      )

      if result[:success]
        messages << t('flash.notifications.event_settings_saved')
      else
        success = false
        errors << t('flash.notifications.event_settings_failed')
      end
    end

    respond_with_preferences(success, messages, errors)
  end

  private

  def notification_object_display_name(notification)
    if notification.notifiable.present?
      case notification.notifiable_type
      when 'Ticket'
        ticket = notification.notifiable
        project = ticket.project if ticket.respond_to?(:project)
        project_name = project&.name || 'Unknown Project'
        "#{project_name} - ##{ticket.number} #{ticket.title}"
      when 'Project'
        notification.notifiable.title
      when 'Document'
        notification.notifiable.title
      when 'Note'
        notification.notifiable.title
      else
        notification.notifiable_type.humanize
      end
    else
      t('flash.notifications.notifiable_deleted', type: notification.notifiable_type.humanize)
    end
  rescue StandardError => e
    Rails.logger.error "Error in notification_object_display_name: #{e.message}"
    notification.notifiable_type.humanize
  end

  def extract_submitted_scope_from_params
    # Extract scope hints from hidden form fields if provided
    submitted_events = params[:submitted_event_types]&.compact_blank
    submitted_events -= Notifications::Constants::PREFERENCE_HIDDEN_EVENT_TYPES if submitted_events
    submitted_channels = params[:submitted_channels]&.compact_blank

    return nil unless submitted_events || submitted_channels

    {
      events: submitted_events,
      channels: submitted_channels
    }
  end

  # Whether the address of the inbox names the settings for its lane (?settings=1).
  # A row named beside it wins: one thing stands in the lane (InboxLane).
  def settings_lane_requested?
    params[InboxHelper::INBOX_SETTINGS_PARAM] == InboxHelper::INBOX_SETTINGS_VALUE
  end

  # The settings in the lane of the inbox: the state :settings of the lane
  # (InboxLane#inbox_pane_partial), with what the page of the settings reads.
  def load_settings_lane
    authorize :notifications, :preferences?
    load_notification_settings
    @pane_state = :settings
  end

  # What the sections of the settings show (_settings), in the lane and on the page.
  def load_notification_settings
    # Ticket notification settings (from user.preferences JSONB)
    ticket_prefs = current_user.preferences['ticket_notifications'] || {}
    @ticket_settings = {
      on_status_change: ticket_prefs['on_status_change'] != false,
      on_priority_change: ticket_prefs['on_priority_change'] != false,
      on_comment: ticket_prefs['on_comment'] != false,
      auto_follow_created: ticket_prefs['auto_follow_created'] != false
    }

    @available_event_types = NotificationPreference.event_types.keys -
                             Notifications::Constants::PREFERENCE_HIDDEN_EVENT_TYPES
    @available_channels = NotificationPreference.channels.keys
    @event_settings = event_settings_in_organisation

    # The mail about new messages in a conversation (Conversations::MailJob): one
    # answer for every organisation of the person, asked only where the person
    # has conversations in one of them. nil: the settings do not ask.
    @conversation_mail = (current_user.notification_settings.conversation_mail if Conversations.enabled_for?(current_user))
  end

  # The table of events, kept per organisation: whether each event and channel is
  # delivered, as the delivery resolves it without a scope (NotificationPreference.resolve_for):
  # the row of this organisation, else the person's row for every organisation (a bounce
  # writes one), else the default, on; and a row on but never delivered (frequency 'never',
  # held back by Notifications::Suppressor) is off. A section sends every switch it draws, so
  # a switch drawn otherwise wrote a channel nobody touched with one change of its section.
  def event_settings_in_organisation
    rows = current_user.notification_preferences
                       .where(organisation_id: [current_organisation.id, nil], scope_type: nil, scope_id: nil)
                       .index_by { |row| [row.event_type, row.channel, row.organisation_id] }

    @available_event_types.index_with do |event_type|
      @available_channels.index_with do |channel|
        row = rows[[event_type, channel, current_organisation.id]] || rows[[event_type, channel, nil]] ||
              NotificationPreference.create_default_for(user: current_user, event_type: event_type, channel: channel)
        row.should_deliver_now?
      end
    end
  end

  # A section that saves itself (preferences-autosave) asks for JSON and says
  # "Gespeichert" or why not beside its heading. A form sent without JavaScript (its
  # <noscript> button) goes back to where it was sent from: the lane of the inbox or
  # the page of the settings (return_to), with the answer as a flash.
  def respond_with_preferences(success, messages, errors)
    respond_to do |format|
      format.json do
        render json: { success: success, errors: errors }, status: (success ? :ok : :unprocessable_content)
      end
      format.html do
        flash_message = if success
                          { notice: messages.any? ? messages.to_sentence : t('flash.notifications.settings_saved') }
                        else
                          { alert: t('flash.notifications.settings_error', error: errors.to_sentence) }
                        end
        redirect_to preferences_return_path, **flash_message
      end
    end
  end

  # The lane comes back beside the list its form carries (_settings_section), read
  # through the list's own parameters only, so the answer stays in this inbox.
  def preferences_return_path
    if params[:return_to] == 'lane'
      helpers.inbox_settings_lane_path(request.request_parameters)
    else
      preferences_organisation_notifications_path(current_organisation)
    end
  end

  public

  def mark_group_read
    authorize @notification, :mark_group_read?

    # Mark all notifications in the same group as read. A row that is listed in a
    # place of its own here is no row of the list of the notifications and stays
    # as it is, in a group and alone.
    if @notification.grouped?
      # Find all notifications with the same group_key for this user
      grouped_notifications = listed_here(
        policy_scope(current_user.notifications)
          .for_current_tenant_user(current_user)
          .channel_in_app
          .where(group_key: @notification.group_key)
      ).unread

      grouped_notifications.bulk_transition!(
        state: 'read',
        read_at: Time.current
      )

      render json: group_read_answer(grouped_notifications.count)
    elsif Inbox::ListedElsewhere.row?(@notification)
      render json: group_read_answer(0)
    else
      # Just mark this single notification as read, under its lock as in #show.
      @notification.with_lock { @notification.mark_as_read! }

      render json: {
        success: true,
        marked_count: 1,
        message: 'Marked notification as read'
      }
    end
  rescue StandardError => e
    render json: {
      success: false,
      error: e.message
    }, status: :unprocessable_entity
  end

  def activities
    authorize @notification, :activities?
    # The event in words, as the inbox row says it (Inbox::ActivityLine): the
    # reader's language, never the stored action key.
    line = Inbox::ActivityLine.new(@notification)

    # Return individual activities that make up this grouped notification
    if @notification.grouped?
      actor_ids = group_actor_ids_newest_first(@notification)
      activities_data = []

      # Batch load all actors to prevent N+1 queries
      actors = User.where(id: actor_ids).index_by(&:id)

      actor_ids.each_with_index do |actor_id, index|
        actor = actors[actor_id]
        next unless actor

        # Estimated, the row keeps no time per actor: back from when the latest
        # event happened, never before the earliest one. Not last_event_at, the
        # moment the event reached the row: a retried fanout would date every
        # actor by its delay.
        estimated_time = [@notification.happened_at - (index * 30).seconds, @notification.first_event_at].max

        activities_data << {
          actor_name: actor.full_name,
          action: line.event_words,
          timestamp: estimated_time,
          time_ago: helpers.time_ago_in_words(estimated_time)
        }
      end

      render partial: 'notifications/group_activities',
             locals: { activities: activities_data }
    else
      # Single notification - return basic info
      activity_data = [{
        actor_name: @notification.actor&.full_name || t('views.organisations.notifications.item.system_actor'),
        action: line.event_words,
        timestamp: @notification.happened_at,
        time_ago: helpers.time_ago_in_words(@notification.happened_at)
      }]

      render partial: 'notifications/group_activities',
             locals: { activities: activity_data }
    end
  rescue StandardError => e
    Rails.logger.error "Failed to load notification activities: #{e.message}"
    render json: {
      success: false,
      error: 'Failed to load activities'
    }, status: :internal_server_error
  end

  private

  # The actors of a grouped row for its activities popover, the actor of the
  # event the row's line names (actor_id) first, then the others newest first.
  # RowEvents.fold! keeps actor_ids oldest first with that actor last; a row
  # folded before it kept them in the order they first came, with the leading
  # actor anywhere (Ada, Ben, Ada again: [Ada, Ben], actor_id Ada).
  def group_actor_ids_newest_first(notification)
    lead = notification.actor_id
    others = Array(notification.payload['actor_ids']).compact.uniq - [lead]
    [lead, *others.reverse].compact
  end

  def set_notification
    @notification = policy_scope(current_user.notifications)
                    .for_current_tenant_user(current_user)
                    .channel_in_app
                    .find(params[:id])
  end

  def conversation_row?(notification)
    notification.notifiable_type == 'Conversation'
  end

  # Where a row about a conversation leads. Where conversations have a list of
  # their own in this organisation (Inbox::ListedElsewhere, the one owner of that
  # question), to that list with the conversation in its lane: the address a link
  # in a mail and an old bookmark of the row end at. The row is its recipient's
  # only while they read the conversation (NotificationPolicy, Notification.readable),
  # and the page there asks the read rule again. Nothing is read on the way: the
  # conversation's page says what it showed. The address is the one every door
  # of an inbox to that list answers (InboxLane#messages_door_to): of the address
  # the row was opened with only the viewport travels. Where conversations are
  # off, the row leads where it led before, and names no conversation.
  def conversation_redirect_target(notification)
    return notification_redirect_target_with_params(notification) unless Inbox::ListedElsewhere.row?(notification)

    messages_door_to(conversation: notification.notifiable_id)
  end

  def set_notification_for_open
    # For the open action, we need to find notifications from ANY channel
    # because email notifications need to be openable too
    @notification = Notification.where(
      id: params[:id],
      recipient_id: current_user.id,
      organisation_id: current_organisation.id
    ).first

    unless @notification
      # Try to find the notification anyway to get the target
      notification = Notification.where(id: params[:id]).first

      if notification
        # Notification exists but belongs to different user
        # Still try to navigate to the target if user has access
        if notification.notifiable_type == 'Ticket' && notification.notifiable
          ticket = notification.notifiable
          # Only on to a ticket the person may read: a redirect to one they may not
          # would confirm that it exists, and where.
          if ticket.project && ticket.project.organisation_id == current_organisation.id && policy(ticket).show?
            # User has access to the ticket, redirect there with a warning
            flash[:warning] = t('flash.notifications.wrong_user')

            target_path = safe_notification_target_path(notification)
            if target_path && target_path != '#'
              redirect_to append_notification_redirect_params(target_path),
                          allow_other_host: false, status: :see_other
              return
            end
          end
        end

        # Can't access the target, redirect to notifications with message
        flash[:alert] = t('flash.notifications.wrong_user_redirect')
        redirect_to organisation_notifications_path(current_organisation) and return
      end

      # Notification doesn't exist at all
      flash[:alert] = t('flash.notifications.not_found_deleted')
      redirect_to organisation_notifications_path(current_organisation) and return
    end

    # Still check authorization
    authorize @notification
  end

  # Bundling: set all in_app notifications of the same notifiable (ticket) to
  # one target state. read → only unread; archived → all non-
  # archived; unarchived → the archived ones back to read. Via update_all (no callbacks) — consistent with
  # mark_all_read/archive_all. mark_unread DELIBERATELY does NOT cascade (only the
  # newest/displayed notification flips back to unread).
  # Only rows the person sees: rows about the same project can differ by the area of
  # their event, and a hidden one archived along would be gone when the right returns.
  # The write of a row action: the row and, bundled, its siblings
  # (Actors::ChangeNotificationState, shared with the inbox above the
  # organisations). A refusal is none the reader can act on: it raises, as the
  # bare update! did before.
  def change_notification_state!(change)
    result = Actors::ChangeNotificationState.call(notification: @notification, change: change, current_user: current_user)
    raise Actors::ActorError, result.errors unless result.success?
  end

  def mark_notifications_for_notifiable(notification, all_channels: false)
    return unless notification.notifiable

    scope = policy_scope(current_user.notifications)
            .for_current_tenant_user(current_user)

    # Optionally filter by channel (default: only in_app)
    scope = scope.channel_in_app unless all_channels

    scope = scope.where(
      notifiable_type: notification.notifiable_type,
      notifiable_id: notification.notifiable_id
    )

    unread_ids = scope.unread.pluck(:id)
    return if unread_ids.blank?

    scope.where(id: unread_ids).bulk_transition!(state: 'read', read_at: Time.current)

    Notification.where(id: unread_ids).find_each do |notif|
      Notifications::BroadcastService.new(notif).broadcast_update
    rescue StandardError => e
      Rails.logger.warn("Failed to broadcast notification update for #{notif.id}: #{e.class}: #{e.message}")
    end
  rescue StandardError => e
    Rails.logger.warn("Failed to mark notifications as read via deep link: #{e.class}: #{e.message}")
  end

  def safe_notification_target_path(notification)
    path = view_context.notification_target_path(notification)
    return path if path.present? && path != '#'

    organisation_notifications_path(current_organisation)
  rescue StandardError => e
    Rails.logger.warn("Falling back to notifications index for redirect: #{e.class}: #{e.message}")
    organisation_notifications_path(current_organisation)
  end

  def notification_redirect_target_with_params(notification)
    append_notification_redirect_params(safe_notification_target_path(notification))
  end

  # Appends the deep link params to the redirect target path:
  # - from_notification signals the notification origin to the frontend
  # - source is preserved (e.g. source=email, source=inbox)
  # - viewport MUST be passed through: the viewport Stimulus controller
  #   (tickets page) appends ?viewport=mobile to the /open URL still standing
  #   in the address bar on the mobile switch. If the redirect swallows the
  #   param, the target renders in desktop mode and the client reloads /open
  #   endlessly (inbox mobile infinite loop, bug 2026-06-11).
  def append_notification_redirect_params(target_path)
    extra = ['from_notification=true']
    extra << "source=#{CGI.escape(params[:source])}" if params[:source].present?
    extra << "viewport=#{params[:viewport]}" if ALLOWED_VIEWPORT_MODES.include?(params[:viewport])

    separator = target_path.include?('?') ? '&' : '?'
    "#{target_path}#{separator}#{extra.join('&')}"
  end

  # Whitelist-based filtering for NotificationPreference updates.
  # Only known event types and channels are accepted.
  def preference_update_params
    return {} unless params[:preferences]

    allowed_events = NotificationPreference.event_types.keys - Notifications::Constants::PREFERENCE_HIDDEN_EVENT_TYPES
    allowed_channels = NotificationPreference.channels.keys

    sanitized = {}
    params[:preferences].each do |event_type, channels|
      next unless allowed_events.include?(event_type.to_s)
      next unless channels.respond_to?(:each)

      sanitized[event_type] = {}
      channels.each do |channel, settings|
        next unless allowed_channels.include?(channel.to_s)
        next unless settings.respond_to?(:[])

        sanitized[event_type][channel] = { 'enabled' => settings['enabled'] }
      end
    end

    sanitized
  end

  def filter_params
    params.permit(:search, :project_id, :state, :event_type, :view_mode, :page, :period,
                  state_filters: [])
  end

  # The bulk bar of the inbox names its requests (selection=1). One of them
  # without ids would be the whole-inbox action the bar never offers, so it is
  # refused; the header dropdown asks for that action without the marker.
  #
  # The write of the bar: the selected rows of this inbox and, bundled, the
  # other notifications about their tickets (Actors::ChangeNotificationStates,
  # shared with the inbox above the organisations). One ticket is one row: in
  # the bundled view a row carries the id of its newest notification only, and
  # archiving that one alone left the row standing with the next. Answers the
  # number of notifications changed. A refusal is none the reader can act on:
  # it raises.
  def change_selected_states!(scope, selected_ids, change)
    actor = Actors::ChangeNotificationStates.new(
      ids_by_organisation: { current_organisation => scope.where(id: selected_ids).pluck(:id) },
      change: change, current_user: current_user
    )
    result = actor.call
    raise Actors::ActorError, result.errors unless result.success?

    actor.changed_count
  end

  def empty_selection?(selected_ids)
    params[:selection].present? && selected_ids.empty?
  end

  # The answer of mark_group_read for a group, with the number it names.
  def group_read_answer(count)
    { success: true, marked_count: count, message: "Marked #{count} notifications as read" }
  end

  # The number at "Ungelesen" of the list head: the unread rows the list of the
  # notifications shows. Where a message has a place of its own in this
  # organisation, that is the notifications number of the navigation
  # (Notifications::UnreadSplit, which asks Inbox::ListedElsewhere); where it has
  # none, everything unread, as before. An action asks after its own write.
  def list_unread_count
    sidebar_unread.notifications_count
  end

  # The rows of `scope` that the list of the notifications of this organisation
  # shows: without the rows that are listed in a place of their own here
  # (Inbox::ListedElsewhere; InboxLane#listed_elsewhere_here names the organisation).
  # For what acts on or counts "everything" outside the seam of the list.
  def listed_here(scope)
    Inbox::ListedElsewhere.without(scope, organisation_ids: listed_elsewhere_here)
  end

  def refuse_empty_selection
    message = t('flash.notifications.nothing_selected')
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.replace('flash_messages', partial: 'shared/flash',
                                                                    locals: { type: :alert, message: message }),
               status: :unprocessable_content
      end
      format.html { redirect_to organisation_notifications_path(current_organisation), alert: message }
      format.json { render json: { error: message }, status: :unprocessable_content }
    end
  end

  # Builds the presenter with the current filter/pagination state.
  # Used in index AND in the stream templates after state changes, so that
  # live update and initial render use the same code.
  #
  # State filter param sources (priority):
  # 1. params[:state_filters] (a status view link or a form of the list head)
  # 2. Referrer URL (Stimulus fetch without param, e.g. delayed mark-read)
  # 3. Default → no filters
  def build_master_list_presenter(extra_params = {})
    merged = filter_params.to_h.merge(extra_params.transform_keys(&:to_s))
    merge_referrer_filters(merged) unless request.get? || request.head?
    Inbox::MasterListPresenter.clean_filters(merged)

    # The rows and the presenter read the SAME filters. The rows used to be
    # read with the request's own (none, on an action address) while the
    # presenter had the referrer's: a list narrowed to a project showed every
    # project again after the first stream.
    base_scope = Inbox::MasterListPresenter.narrow(
      policy_scope(current_user.notifications).for_current_tenant_user(current_user).channel_in_app,
      merged, time_zone: current_user.time_zone, listed_elsewhere_in: listed_elsewhere_here
    )
    Inbox::MasterListPresenter.new(
      page: params[:page],
      scope: base_scope,
      params: merged,
      through_page: (params[:through_page] if action_name == 'row'),
      time_zone: current_user.time_zone
    )
  end
  helper_method :build_master_list_presenter

  # Referrer fallback for ALL master filter dimensions, on action addresses
  # only. On Stimulus fetches (e.g. delayed mark-read) and member action
  # forms, the action URL carries no filter context: it lives only in the
  # inbox URL (= referrer). Per dimension: only adopt if params did NOT
  # explicitly set the key (explicit user choice wins).
  # ⚠️ Never on a GET of the inbox itself: its address says what the list
  # shows, and the page before it (the referrer of a pill, of the reset link)
  # would bring back the search the reader has just dropped.
  def merge_referrer_filters(merged)
    ref = master_filters_from_referrer
    merged['state_filters'] = ref[:state_filters] if !params.key?(:state_filters) && ref[:state_filters].any?
    %w[view_mode search project_id event_type period].each do |key|
      merged[key] = ref[key.to_sym] if !params.key?(key) && ref[key.to_sym].present?
    end
  end

  # Extracts the master filter dimensions from the referrer (inbox URL).
  def master_filters_from_referrer
    blank = { state_filters: [], view_mode: nil, search: nil, project_id: nil, event_type: nil, period: nil }
    q = inbox_referrer_query
    return blank unless q

    {
      state_filters: Array(q['state_filters']).reject(&:blank?),
      view_mode: q['view_mode'].presence,
      search: q['search'].presence,
      project_id: q['project_id'].presence,
      event_type: q['event_type'].presence,
      period: q['period'].presence
    }
  end

  # Shared guard for both referer-based filter fallbacks: the Referer header
  # is user-controlled, so parsing must never break the request. URI.parse
  # raises URI::InvalidURIError on malformed referers; Rack's nested-query
  # parser raises ParameterTypeError (conflicting nesting like `a[]=1&a[b]=2`),
  # ParamsTooDeepError and InvalidParameterError on hostile query strings.
  # Any parse failure degrades to nil (= no referrer filter context).
  # Returns the parsed query hash, or nil unless the referer is the inbox URL.
  def inbox_referrer_query
    ref = request.referer.to_s
    return nil if ref.empty?

    uri = URI.parse(ref)
    return nil unless uri.path == organisation_notifications_path(current_organisation)

    Rack::Utils.parse_nested_query(uri.query || '')
  # NOTE: on a Rack bump to >= 3.1.16 / 3.2 also rescue
  # Rack::QueryParser::QueryLimitError (new umbrella for query limits).
  rescue URI::InvalidURIError, Rack::QueryParser::ParameterTypeError,
         Rack::QueryParser::InvalidParameterError, Rack::QueryParser::ParamsTooDeepError
    nil
  end

  # After member actions (archive/unarchive/mark_read/mark_unread) we want
  # to also update the pane, in case the affected notification
  # is currently open. Sets @selected_notification + @pane_state, so that
  # update.turbo_stream.erb can re-render the pane partial.
  # The open notification is the one the page's address names (?notification=,
  # the referrer), NOT the one acted on: since the "···" menu of a row acts on
  # any row, taking the acted one swapped the lane's buttons to it and moved
  # the selected row (spec/requests/inbox_row_actions_spec.rb).
  def setup_pane_vars_from_action_notification
    return unless @notification

    @selected_notification = open_notification_from_referrer
    # What the lane shows for the acted row, when it is the open one (Inbox::LaneKind):
    # the head of a ticket, of a note or of an event card gets its new buttons alike.
    if @selected_notification&.id == @notification.id && (kind = lane_kind_for_head(@notification))
      @lane_kind = kind
      @pane_state = LANE_STATES.fetch(kind.body)
    end

    # Derive active filters from the source URL, so that update.turbo_stream.erb
    # can decide whether the notification still matches the filter or must be
    # removed from the list.
    @active_state_filters = active_state_filters_from_request
    @notification_still_in_filter = notification_matches_state_filters?(
      @notification, @active_state_filters
    )
  end

  # The notification open in the lane of the page the action came from, through
  # the policy scope like the pane loader; nil without one.
  def open_notification_from_referrer
    id = inbox_referrer_query&.dig('notification').presence
    return nil unless id.is_a?(String)
    return @notification if id == @notification.id

    policy_scope(current_user.notifications).for_current_tenant_user(current_user).find_by(id: id)
  end

  # Reads state_filters[] either from params (pill click) or from the
  # referrer URL (delayed mark-read from a Stimulus fetch without param).
  # IMPORTANT: if params[:state_filters] is present (even empty/blank),
  # it is an EXPLICIT user choice — no referrer fallback.
  def active_state_filters_from_request
    return Array(params[:state_filters]).reject(&:blank?) if params.key?(:state_filters)

    query = inbox_referrer_query
    return [] unless query

    Array(query['state_filters']).reject(&:blank?)
  end

  # Corresponds to the default filter logic from index: without explicit filters
  # = "everything except archived"; with filters = explicit selection.
  def notification_matches_state_filters?(notification, filters)
    if filters.empty?
      !notification.state_archived?
    else
      allowed = []
      allowed += %w[queued sent delivered] if filters.include?('unread')
      allowed << 'read'     if filters.include?('read')
      allowed << 'archived' if filters.include?('archived')
      allowed.include?(notification.state)
    end
  end
  helper_method :notification_matches_state_filters?
end
