# frozen_string_literal: true

# The bottom bar of the phone shell. It carries the two unread numbers of the
# organisation (Notifications::UnreadSplit), each at its own place: the
# notifications as a number at "Mitteilungen", and the messages as a dot at
# "Mehr", because their row "Nachrichten" stands on the page behind it. Both
# follow the live count (notification-count-listener), each its own number.
class NeoMobileNavComponent < ViewComponent::Base
  # unread: the two numbers, when the page counted them already (the layout
  # hands its own); without them the bar counts for itself.
  def initialize(user:, organisation:, current_project: nil, unread: nil)
    @user = user
    @organisation = organisation
    @current_project = current_project
    @unread = unread
  end

  private

  attr_reader :user, :organisation, :current_project

  def show_notifications?
    user.present? && organisation.present?
  end

  # The same two numbers the live badge broadcast writes into the bar afterwards.
  def unread
    @unread ||= Notifications::UnreadSplit.call(user: user, organisation: organisation)
  end

  # At "Mitteilungen": the notifications only.
  def unread_count
    unread.notifications_count
  end

  # Behind "Mehr": the conversations with something unread.
  def messages_count
    unread.messages_count
  end

  # The dot at "Mehr" has a seat only where conversations are switched on in
  # this organisation. There it stays in the page at zero, out of sight, so
  # the live count has something to show.
  def messages_dot?
    organisation.present? && Conversations.enabled_in?(organisation)
  end

  # What the link of a bar item carries beyond its address: the two items
  # with a number say it to a screen reader and follow it live.
  def link_options(item)
    { class: ('is-active' if helpers.mobile_active_destination == item[:key]),
      aria: { current: ('page' if request.path == URI.parse(item[:path]).path), label: spoken_label(item[:key]) },
      data: listener_data(item[:key]) }
  end

  def spoken_label(key)
    case key
    when 'inbox' then helpers.navigation_notifications_label(unread_count)
    when 'more' then (messages_count.positive? ? t('mobile.more_unread_messages') : t('mobile.more')) if messages_dot?
    end
  end

  def listener_data(key)
    case key
    when 'inbox' then helpers.unread_count_listener_data(count: unread_count, zero: t('mobile.inbox'), one: t('mobile.inbox'),
                                                         other: t('mobile.inbox'))
    when 'more' then messages_dot? ? more_listener_data : {}
    else {}
    end
  end

  # No number in the words: the dot says that there is something, the row
  # behind "Mehr" says how much.
  def more_listener_data
    helpers.unread_count_listener_data(count: messages_count, zero: t('mobile.more'), one: t('mobile.more_unread_messages'),
                                       other: t('mobile.more_unread_messages'), follows: 'messages', include_count: false)
  end
end
