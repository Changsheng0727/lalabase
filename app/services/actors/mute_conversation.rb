# frozen_string_literal: true

# Mutes a conversation for the person who asks, or ends their mute
# ("Stummschalten" in the "···" of its head).
#
# A mute is a NotificationSubscription in mode mute for the person and the
# conversation, the one kind of subscription a conversation has. A muted
# participant gets no inbox row for a new message
# (Notifications::ConversationNotifier) and keeps the conversation in their
# archive when somebody writes (Actors::PostToConversation). Whether somebody is
# muted is asked of Conversation#muted_by? and nothing else. Without a row the
# count at "Nachrichten" does not move, so the person's open list of the
# conversations does not follow such a message until something else makes it
# ask, the tab looked at again or a reply of their own
# (conversation_list_live_controller).
#
# Whoever reads the conversation mutes it for themselves
# (ConversationPolicy#mute?, under the lock of the conversation row). Asking
# twice changes nothing. An unread row of the person stays as it was.
module Actors
  class MuteConversation < BaseActor
    def initialize(conversation:, current_user:, muted:)
      super()
      @conversation = conversation
      @current_user = current_user
      @muted = muted
    end

    def record
      @conversation
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).mute?

        @muted ? mute : unmute
      end
    end

    private

    def mute
      subscription = @conversation.notification_subscriptions.find_or_initialize_by(user_id: current_user.id)
      return if subscription.persisted? && subscription.mode_mute?

      subscription.assign_attributes(organisation: @conversation.organisation, mode: 'mute',
                                     source: NotificationSubscription::SOURCE_SELF)
      subscription.save!
    end

    def unmute
      @conversation.notification_subscriptions.where(user_id: current_user.id).delete_all
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
