# frozen_string_literal: true

# Whether the mail about new messages in a conversation may go to one of its
# participants, apart from the read rule: conversations are switched on in the
# conversation's organisation, the person's answer is not "never" (a stop the
# mail machinery wrote after a bounce, a complaint or an unsubscribe reads as
# "never": User::NotificationSettings#conversation_mail), and they did not mute
# the conversation.
#
# ONE place for these gates, asked at every step a mail takes:
# * Conversations::MailJob, before it writes the mail;
# * EmailDeliveryJob through Notifications::DeliveryRules, before the mail
#   leaves: a retry, the sweep that hands a lost row over again, and the admin's
#   resend meet the same gates as the first send;
# * Notifications::ConversationNotifier (#wanting), before it starts a clock:
#   a person who can get no mail gets no clock and no job.
#
# Whether the person still reads the conversation is the read rule, which each
# of them asks on its own (Conversation#visible_to?, Notification.accessible_for,
# Conversation#visible_participants). The switch is not asked by #wanting: the
# notifier runs inside a writer, and writers never ask it (the job asks it
# before anything goes).
#
# Entry point: open?
module Conversations
  module MailGate
    NEVER = User::NotificationSettings::CONVERSATION_MAIL_NEVER

    module_function

    def open?(conversation:, user:)
      return false if conversation.nil? || user.nil?

      Conversations.enabled_in?(conversation.organisation) &&
        user.notification_settings.conversation_mail != NEVER &&
        muted_user_ids(conversation, [user.id]).empty?
    end

    # The users of `users` whose answer and mute let a mail about this
    # conversation go, in their order. Two queries for any number of users (the
    # stops, the mutes); the answers are read from the loaded users.
    def wanting(conversation:, users:)
      return [] if users.empty?

      answers = User::NotificationSettings.conversation_mail_of(users)
      muted = muted_user_ids(conversation, users.map(&:id))
      users.select { |user| answers.fetch(user.id) != NEVER && muted.exclude?(user.id) }
    end

    # The subscription of the conversation in the mode every muted subject uses.
    def muted_user_ids(conversation, user_ids)
      NotificationSubscription.where(user_id: user_ids, subscribable: conversation).mode_mute.pluck(:user_id).to_set
    end
    private_class_method :muted_user_ids
  end
end
