# frozen_string_literal: true

# Presenter for notification data for use in mailer views and other contexts
# where ViewComponents are not available.
#
# PURPOSE:
# Separates view logic from the model and provides consistent presentation.
#
# USAGE:
# presenter = NotificationPresenter.new(notification)
# presenter.title  # => "Ticket assigned"
# presenter.message # => "Tim assigned ticket #123 to you"

class NotificationPresenter
  include Notifications::Constants

  attr_reader :notification

  delegate :recipient, :actor, :notifiable, :event_type, :grouped?,
           :group_count, :payload, :priority, :unread?, :organisation,
           to: :notification

  def initialize(notification)
    @notification = notification
  end

  def title
    I18n.t("notifications.titles.#{event_type}", default: event_type.humanize)
  end

  def message
    if grouped?
      I18n.t("notifications.messages.#{event_type}_grouped",
             count: group_count,
             actor: actor_display_name,
             notifiable: notifiable_display_name,
             **sentence_values)
    else
      I18n.t("notifications.messages.#{event_type}",
             actor: actor_display_name,
             notifiable: notifiable_display_name,
             **sentence_values)
    end
  rescue I18n::MissingInterpolationArgument => e
    Rails.logger.warn "Notification #{notification.id} has mismatched event_type '#{event_type}' and payload: #{e.message}"
    fallback_message
  rescue StandardError => e
    Rails.logger.warn "Error generating notification message for #{notification.id}: #{e.message}"
    fallback_message
  end

  def icon
    EVENT_TYPE_ICONS.fetch(event_type, DEFAULT_ICON)
  end

  private

  def fallback_message
    I18n.t('notifications.fallback_message', actor: actor_display_name, subject: notifiable_display_name)
  end

  # The values a sentence names. The fanout writes the details of an event under
  # payload['parameters'] (Notifications::FanoutService#build_payload), not at the
  # top, so until API 1.23 the sentences of a comment, an assignment, a status and
  # a priority found none of their values and every one of them fell back. Three
  # values come from there and from the subject: `excerpt` (a public comment's
  # post_excerpt, also read at the top of an older payload), `status` (the new
  # status) and `ticket` ("#12 Title"). A value that is missing is not set, so a
  # sentence that needs it still falls back (a private comment has no excerpt). A
  # key at the top of the payload wins: a row in the older shape keeps its value.
  def sentence_values
    stored = notification.payload || {}
    parameters = stored['parameters'].is_a?(Hash) ? stored['parameters'] : {}
    {
      excerpt: parameters['post_excerpt'].presence || stored['post_excerpt'].presence,
      status: parameters['to_status'].presence,
      ticket: (notifiable_display_name if about_a_ticket?)
    }.compact.merge(stored.symbolize_keys)
  end

  # Asked of the row's type first: the subject of any other row is not loaded
  # for it (a conversation's never is, notifiable_display_name).
  def about_a_ticket?
    notification.notifiable_type == 'Ticket' && notifiable.is_a?(Ticket)
  end

  def actor_display_name
    actor&.full_name || 'System'
  end

  def notifiable_display_name
    # A conversation's title is for the people in it: a row about one is named
    # by its event.
    return title if notification.notifiable_type == 'Conversation'

    case notifiable
    when Ticket
      "##{notifiable.number} #{notifiable.title}"
    when Project
      notifiable.name
    when Document
      # Document has no name: its title lives on the current version. With
      # `.name` the presenter raised INSIDE its own fallback (the rescue calls
      # this method again), so a Document notifiable crashed every caller.
      notifiable.title
    else
      notifiable.try(:title) || notifiable.try(:name) || notifiable.class.name
    end
  end
end
