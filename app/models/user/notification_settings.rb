# frozen_string_literal: true

class User < ApplicationRecord
  # === Ticket notification settings (user split, slice 4) ===
  # Simple on/off toggles, kept in preferences['ticket_notifications']
  # (JSONB), that define what "watching a ticket" means. Deliberately NOT
  # org-scoped: the toggles are global per user, so there is no org_key
  # handling here (unlike sidebar pins / org colors). Plain PORO holding a
  # user reference; writes go through user.preference_store.set! because the
  # legacy writer persisted with save! — callers rely on a raise for an
  # invalid user, see #update. Access goes through User#notification_settings
  # (memoized there => same lifetime as the other per-instance caches).
  #
  # User keeps a delegation facade for ticket_notification_enabled_for? and
  # ticket_auto_follow_created? on purpose: those run in the notification
  # delivery hot path (Notifications::FanoutService inside Solid Queue jobs)
  # and an after_create_commit callback (Ticket#auto_subscribe_creator) —
  # their call sites and the existing user-level spec stubs stay stable.
  class NotificationSettings
    # Storage slot inside users.preferences (JSONB).
    PREF_KEY = 'ticket_notifications'

    def initialize(user)
      @user = user
    end

    # All predicates default to true (via != false) so users without
    # explicit settings get all notifications.
    def ticket_notify_on_status_change?
      setting('on_status_change') != false
    end

    def ticket_notify_on_priority_change?
      setting('on_priority_change') != false
    end

    def ticket_notify_on_comment?
      setting('on_comment') != false
    end

    def ticket_auto_follow_created?
      setting('auto_follow_created') != false
    end

    # Maps a notification event type to its controlling toggle. Beware:
    # 'ticket_blocker' hangs off the PRIORITY toggle, not the comment one.
    def ticket_notification_enabled_for?(event_type)
      case event_type
      when 'ticket_status_changed' then ticket_notify_on_status_change?
      when 'ticket_blocker' then ticket_notify_on_priority_change?
      when 'ticket_commented' then ticket_notify_on_comment?
      else true # assignments, mentions, system messages: always
      end
    end

    # Shallow merge into the slot only: sibling keys inside the slot and
    # foreign preference slots survive. Persists via save! (raises on an
    # invalid user) — bit-identical to the legacy writer on User.
    def update(settings)
      current = user.preferences[PREF_KEY] || {}
      store.set!(PREF_KEY, current.merge(settings))
    end

    # === Mail about new messages in a conversation ===
    # One question with three answers, for all organisations of the person:
    #   never      no mail about conversations
    #   when_away  five minutes after the first unread message, but while the
    #              person is in Lalabase only once a message stayed unread for
    #              an hour (the default)
    #   always     five minutes after the first unread message, whatever the
    #              presence says
    # The five minutes and the hour are fixed (Conversations::MailJob), so the
    # line under one's own new message stays true for everybody. The in-app
    # row of a conversation has no switch: it IS the unread state. Not in the
    # table of events and channels: a slot of its own in users.preferences,
    # beside the ticket switches.
    #
    # One row of NotificationPreference counts all the same: the one the mail
    # machinery writes when an address bounced for good, a mail was marked as
    # spam or the provider reported an unsubscribe (EmailLog, a global row of
    # this event and the mail channel, switched off). It reads as "never", so
    # the settings page shows what happens, and the person's next answer takes
    # it away, as switching a mail of any other event on again does.
    CONVERSATION_PREF_KEY = 'conversation_notifications'
    CONVERSATION_MAIL_NEVER = 'never'
    CONVERSATION_MAIL_WHEN_AWAY = 'when_away'
    CONVERSATION_MAIL_ALWAYS = 'always'
    CONVERSATION_MAIL_CHOICES = [CONVERSATION_MAIL_NEVER, CONVERSATION_MAIL_WHEN_AWAY, CONVERSATION_MAIL_ALWAYS].freeze
    CONVERSATION_MAIL_DEFAULT = CONVERSATION_MAIL_WHEN_AWAY

    # The stored answer, or the default for none and for a value that is no
    # answer (the slot is JSON anybody's code could have written).
    def conversation_mail
      return CONVERSATION_MAIL_NEVER if self.class.conversation_mail_stops(user_id: user.id).where(enabled: false).exists?

      stored_conversation_mail
    end

    # The answers of several users at once, by user id: one query for the stops,
    # the stored answers from the loaded users (Conversations::MailGate#wanting,
    # for every recipient of a post).
    def self.conversation_mail_of(users)
      stopped = conversation_mail_stops(user_id: users.map(&:id)).where(enabled: false).pluck(:user_id).to_set
      users.to_h do |user|
        [user.id, stopped.include?(user.id) ? CONVERSATION_MAIL_NEVER : user.notification_settings.stored_conversation_mail]
      end
    end

    # The global rows of this event and the mail channel (EmailLog writes them
    # after a bounce, a complaint or an unsubscribe of the provider).
    def self.conversation_mail_stops(user_id:)
      NotificationPreference.global.where(user_id: user_id, organisation_id: nil, channel: 'email',
                                          event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED)
    end

    # The answer as the person gave it, without the stop of the mail machinery.
    def stored_conversation_mail
      value = user.preferences.dig(CONVERSATION_PREF_KEY, 'mail')
      CONVERSATION_MAIL_CHOICES.include?(value) ? value : CONVERSATION_MAIL_DEFAULT
    end

    # The two writes of a new answer, which Actors::SetConversationMail runs in
    # one transaction: the answer, and the stop of the mail machinery taken away
    # (the person's answer is newer than it, as switching a mail of any other
    # event on again takes its stop away). Neither checks the choice; the actor
    # does.
    def store_conversation_mail!(choice)
      current = user.preferences[CONVERSATION_PREF_KEY] || {}
      store.set!(CONVERSATION_PREF_KEY, current.merge('mail' => choice))
    end

    def lift_conversation_mail_stop!
      self.class.conversation_mail_stops(user_id: user.id).delete_all
    end

    private

    attr_reader :user

    def store
      user.preference_store
    end

    # Raw toggle value from the slot (nil when unset).
    def setting(key)
      user.preferences.dig(PREF_KEY, key)
    end
  end
end
