# frozen_string_literal: true

# The two unread numbers of an organisation's navigation as markup: the frame
# each one stands in, the words that say what it counts, and the mount of the
# listener that follows it live. One place for the sidebar and the phone, so
# "Mitteilungen" and "Nachrichten" are drawn by one rule with a parameter and
# not by a copy each. The numbers themselves come from
# Notifications::UnreadSplit and nowhere else.
module UnreadCountsHelper
  # The listener fills the number into the words itself, so they reach it with
  # the placeholder left in.
  COUNT_TOKEN = '%{count}' # rubocop:disable Style/FormatStringToken -- a placeholder for the listener, not a format string
  PLURAL_FORMS = %w[zero one other].freeze

  # The two count frames of the sidebar.
  #   frame:   the id of the permanent Turbo frame inside the row
  #   words:   the plural key of what the row says about its number
  #   follows: the number of the notifications:count-updated event the frame
  #            takes (the notifications unless it is named)
  #   name:    the visible name of the row, where the words say more than the
  #            eye needs: the eye reads the name and the number, a screen
  #            reader the words (what the number counts)
  PLACES = {
    notifications: { frame: 'nav_notifications_count', words: 'navigation.notifications_label' },
    messages: { frame: 'nav_messages_count', words: 'navigation.messages_label',
                follows: 'messages', name: 'navigation.conversations' }
  }.freeze

  def nav_count_frame_id(place)
    PLACES.fetch(place)[:frame]
  end

  # The mount of notification-count-listener on an element that shows one of
  # the two numbers: the number it starts from, the three texts it switches
  # between, and which number of the event it follows.
  def unread_count_listener_data(count:, zero:, one:, other:, follows: nil, include_count: nil)
    data = { controller: 'notification-count-listener',
             notification_count_listener_count_value: count.to_i,
             notification_count_listener_zero_label_value: zero,
             notification_count_listener_one_label_value: one,
             notification_count_listener_other_label_value: other }
    data[:notification_count_listener_follows_value] = follows if follows
    data[:notification_count_listener_include_count_value] = include_count unless include_count.nil?
    data
  end

  # The mount for one of the two places by its name: a count frame of the
  # sidebar, or the row "Nachrichten" of the phone's "Mehr" page. The number
  # stands in the pill beside the words, never inside them.
  def nav_count_listener_data(place, unread_count)
    place_of = PLACES.fetch(place)
    zero, one, other = PLURAL_FORMS.map { |form| t("#{place_of[:words]}.#{form}", count: COUNT_TOKEN) }
    unread_count_listener_data(count: unread_count, zero: zero, one: one, other: other,
                               follows: place_of[:follows], include_count: false)
  end

  # What stands inside a count frame: the words (the listener's label) and the
  # number (its indicator: hidden at zero, and kept in the page so the live
  # count has something to show).
  def nav_count_label_tag(place, unread_count)
    place_of = PLACES.fetch(place)
    count = unread_count.to_i
    named = place_of[:name].present?
    pill = { class: 'ml-1', data: { notification_count_listener_target: 'indicator' } }
    pill[:aria] = { hidden: true } if named
    words = { class: ('sr-only' if named), data: { notification_count_listener_target: 'label' } }

    safe_join([
      (tag.span(t(place_of[:name]), aria: { hidden: true }) if named),
      tag.span(t(place_of[:words], count: count), **words),
      render(Neo::UnreadMarkerComponent.new(count: count, live: true, **pill))
    ].compact)
  end
end
