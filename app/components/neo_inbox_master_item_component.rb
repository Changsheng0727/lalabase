# frozen_string_literal: true

# Compact list-row representation of a Notification, used in the Inbox
# master list (see doc/inbox_feature_spec.md chapter 4.1).
#
# DELIBERATELY NOT a clone of NeoNotificationCardComponent — the card component
# renders a full-width card look (briefing lane, dropdown). The
# inbox master needs a compact list look (~60px height). The
# data source is shared (Notification model + Notifications::Constants),
# only the display markup differs.
class NeoInboxMasterItemComponent < ViewComponent::Base
  include Notifications::Constants

  def initialize(notification:, selected: false, group_count: 1, group_unread: nil, query_context: nil,
                 organisation_name: nil, conversation_facts: {}, kind_icons: nil)
    @notification = notification
    # Whether the row carries its kind icon: the list's answer for the person who looks
    # (InboxHelper#inbox_conversations_for_viewer?), so every row of one list has one look,
    # whatever organisation it belongs to. A row drawn without the list's answer follows the
    # switch of the instance (Conversations.enabled_for? of nobody).
    @kind_icons = kind_icons
    # What the list read about the conversations of its rows (Conversations::RowFacts, by
    # conversation id), through the read rule, while conversations are switched on. A row
    # about a conversation with a fact names the conversation and its last message;
    # without one (switched off, or a conversation the reader no longer reads) it is
    # titled by its event, as every other surface titles it.
    @conversation_facts = conversation_facts || {}
    # Given on the inbox above the organisations (AllInboxesController), where a
    # row names its organisation and leaves for that organisation's inbox. Its
    # "···" menu and its bulk checkbox act in place there, on addresses of that
    # page (InboxHelper#inbox_row_action_path, #inbox_bulk_action_path).
    @organisation_name = organisation_name
    @selected = selected
    # Bundle counts (grouped view): how many notifications belong to the
    # same ticket, of which unread. group_unread: nil → single mode
    # (chronological), unread state then comes from the individual notification.
    @group_count = group_count
    @group_unread = group_unread
    # Optional: explicit query params for link_url. Needed on turbo_stream
    # re-renders, because request.query_parameters there mirrors the action
    # URL (e.g. ?items=20 instead of the master filter).
    @query_context = query_context
  end

  def render?
    @notification.present?
  end

  private

  attr_reader :notification, :selected, :group_count

  def activity_line
    @activity_line ||= Inbox::ActivityLine.new(notification)
  end

  # "3 neu": how many notifications of a bundled row are unread, shown from
  # two on (one unread is the dot and the bold title already). Chronological
  # rows (group_unread nil) are single notifications and never show it.
  def new_count
    # A conversation folds its messages into ONE row while it is unread
    # (Notifications::RowEvents): the row's own count is the number of new messages.
    count = conversation_fact && unread? ? notification.group_count.to_i : @group_unread.to_i
    count > 1 ? count : 0
  end

  # The title of "n neu": the new messages of a conversation, else the updates the list
  # bundles into the row.
  def new_count_title
    if conversation_fact
      t('views.organisations.notifications.item.conversation_badge_title', count: new_count)
    else
      t('views.organisations.notifications.item.bundle_badge_title', count: group_count)
    end
  end

  # The facts of the conversation this row reports, or nil.
  def conversation_fact
    return @conversation_fact if defined?(@conversation_fact)

    @conversation_fact =
      (@conversation_facts[notification.notifiable_id] if notification.notifiable_type == Notification::CONVERSATION_TYPE)
  end

  # What a conversation is called for the reader: its title, else the others in it, spelled
  # as the reader chose (viewer_display_name), as the lane and the conversation's page call it.
  def conversation_title
    conversation_fact.title ||
      conversation_fact.others.map { |person| helpers.viewer_display_name(person) }.to_sentence.presence ||
      t('views.organisations.conversations.shared.untitled')
  end

  # "Du: ..." or "<Name>: ...", the newest message; nil when there is none yet. An author
  # whose account was erased is no longer loaded: viewer_display_name names them as unknown,
  # as the conversation's page does.
  def conversation_last_line
    return unless conversation_fact.last_line

    author = if conversation_fact.own
               t('views.organisations.conversations.shared.you')
             else
               helpers.viewer_display_name(conversation_fact.last_author)
             end
    t('views.organisations.notifications.item.conversation_last_line', author: author, text: conversation_fact.last_line)
  end

  # The kind icon before the title (Inbox::RowKind), drawn while the person who looks has
  # conversations in an organisation: without, the list looks as it did before the icons.
  def kind_icon
    return unless kind_icons?

    Inbox::RowKind.icon(notification, single: single_event?)
  end

  def kind_icons?
    @kind_icons.nil? ? Conversations.enabled_for?(nil) : @kind_icons
  end

  # The small line under the title: who did what, and in which project. A
  # notification without an actor (a system message) names the event alone.
  # Above the organisations the organisation comes first: it is what tells two
  # rows of two customers apart.
  def meta_line
    if conversation_fact && (last_line = conversation_last_line)
      return [@organisation_name, last_line].compact_blank.join(' · ')
    end

    what = notification.actor ? "#{actor_name} #{event_label}" : event_label
    [@organisation_name, what, project_name].compact_blank.join(' · ')
  end

  def above_organisations?
    @organisation_name.present?
  end

  # What the bulk checkbox says about the row's organisation, above the
  # organisations only: the bulk bar counts the organisations of a selection by
  # id and names them.
  def organisation_data
    return {} unless above_organisations?

    { organisation_id: notification.organisation_id, organisation_name: @organisation_name }
  end

  # In bundled mode the row counts as unread as soon as ANY
  # of its notifications is unread (group_unread). In single mode
  # (group_unread nil) the state of the individual notification counts.
  def unread?
    return false if archived?

    if @group_unread.nil?
      !notification.state_read?
    else
      @group_unread.to_i.positive?
    end
  end

  def archived?
    notification.respond_to?(:state_archived?) && notification.state_archived?
  end

  def actor_name
    activity_line.actor_name
  end

  def time_ago
    activity_line.time_ago
  end

  def event_label
    activity_line.label
  end

  # What the row is titled with: the subject's own name (the ticket's title, the
  # project's name). A row that stands for ONE event on a project whose object
  # has a title (a new note, a new document, a meeting) shows that title, from
  # the payload; a bundle of events keeps the project's name, it is about several
  # things.
  def notifiable_title
    return conversation_title if conversation_fact
    return activity_line.object_title.presence || subject_title if single_event?

    subject_title
  end

  def subject_title
    # A conversation's title is for the people in it: the row is titled by its
    # event instead.
    return if notification.notifiable_type == 'Conversation'

    notifiable = notification.notifiable
    return nil unless notifiable

    notifiable.try(:title).presence ||
      notifiable.try(:name).presence ||
      notifiable.try(:subject).presence
  end

  # One notification that reports one event: no bundle in the list, no group of
  # events merged into the notification (Notifications::GroupKeyBuilder).
  def single_event?
    group_count.to_i <= 1 && notification.group_count.to_i <= 1
  end

  # The row's own project (Notification#label_project), none for a conversation.
  def project_name
    notification.label_project&.name
  end

  # What the lane shows for this row (Inbox::LaneKind), or nil: asked once, and
  # nothing is loaded for it. A row with a kind opens the inbox pane (same URL,
  # just with ?notification=:id, click loads the pane via Turbo frame).
  # Otherwise → deep link as before (full view).
  def lane_kind
    return @lane_kind if defined?(@lane_kind)

    @lane_kind = Inbox::LaneKind.for(notification)
  end

  def link_url
    if lane_kind
      # One builder for every address of the list (InboxHelper): only the
      # dimensions of the list travel, never a stray key of the address.
      helpers.inbox_notification_url(notification, query: @query_context.presence)
    else
      helpers.notification_deeplink_path(notification, source: 'inbox')
    end
  end

  # On mobile (no pane visible) the Stimulus controller navigates
  # to the full view instead — for that it needs the direct ticket URL.
  def fullview_url
    helpers.notification_deeplink_path(notification, source: 'inbox')
  end

  # On desktop (lg+): load the pane. On mobile (< lg): full view (the pane
  # is not visible). Tailwind cannot toggle this directly, so on desktop we
  # provide data-turbo-frame, and Stimulus overrides it on mobile in a
  # follow-up commit if needed. V1: a frame click falls back to
  # _top when the frame does not exist (mobile).
  #
  # turbo-action="advance" provides URL sync: after the frame loads the
  # browser URL is pushed to the link's href → back, reload, share
  # work. See doc/inbox_feature_spec.md chapter 4.8.
  def link_data
    if lane_kind
      # NO turbo_action: 'advance' — that promotes the frame load to a
      # drive visit, which right after loading overwrites the freshly filled pane
      # with the placeholder (visible flicker). URL sync is instead done
      # by the Stimulus controller via history.pushState.
      {
        turbo_frame: 'ticket_pane',
        controller: 'inbox-master-item',
        action: 'click->inbox-master-item#handleClick',
        inbox_master_item_fullview_url_value: fullview_url
      }
    else
      { turbo_frame: '_top' }
    end
  end

  # The name of the row's "···": which notification its actions act on.
  def menu_label
    t('views.organisations.notifications.item.actions_for', title: notifiable_title.presence || event_label)
  end

  # The look lives in the inbox block of application.tailwind.css, the row
  # only names its state: unread (bold title), archived (muted), selected
  # (the shared selected-row tint).
  def row_classes
    ['people-row inbox-row',
     ('inbox-row--unread' if unread?),
     ('inbox-row--archived' if archived?),
     ('selected-row' if selected)].compact.join(' ')
  end
end
