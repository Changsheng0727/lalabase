# frozen_string_literal: true

# Puts a conversation into the archive of the person who asks, or takes it out
# ("Archivieren" in the "···" of its head).
#
# The archive is the person's own: their participant row (archived_at), nobody
# else's. It takes the conversation out of their list (Conversation.not_archived_by)
# and their inbox row out of their unread count (the row is archived, as an
# archived row of the inbox is); the conversation still reads as before. A new
# message takes the conversation out of everybody's archive unless they muted
# it, and its row comes back (Actors::PostToConversation,
# Notifications::RowEvents.reopen!). Taking it out by hand leaves the row as it
# is: nothing new arrived.
#
# Whoever reads the conversation archives it for themselves
# (ConversationPolicy#archive?). Lock order: the conversation row, the
# participant row, the notification row.
module Actors
  class ArchiveConversation < BaseActor
    def initialize(conversation:, current_user:, archived:)
      super()
      @conversation = conversation
      @current_user = current_user
      @archived = archived
    end

    def record
      @participant
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).archive?

        @participant = @conversation.conversation_participants.lock.find_by!(user_id: current_user.id)
        @archived ? archive : @participant.update!(archived_at: nil)
      end
    end

    private

    def archive
      @participant.update!(archived_at: Time.current) unless @participant.archived_at
      row = Notification.readable(Notification.where(notifiable: @conversation, recipient_id: current_user.id,
                                                     channel: Notifications::Constants::CHANNEL_IN_APP),
                                  current_user, @conversation.organisation).first
      return unless row

      row.lock!
      row.archive! unless row.state_archived?
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
