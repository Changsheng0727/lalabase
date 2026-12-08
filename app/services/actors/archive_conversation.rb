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
# Notifications::RowEvents.reopen!). Taken out by hand, the row shows what is
# unread on it: the messages behind the person's read mark, as a read would
# leave the row (#unarchive), and read when there are none.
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
        @archived ? archive : unarchive
      end
    end

    private

    def archive
      @participant.update!(archived_at: Time.current) unless @participant.archived_at
      row = own_row
      return unless row

      row.lock!
      row.archive! unless row.state_archived?
    end

    # The archived row comes back cut by the read mark, the cut of a read
    # (Notifications::RowEvents.read_up_to!, Conversations::UnseenPosts): what
    # the person has not read stays unread, also when a read booked in the
    # archive moved the mark (a read leaves an archived row alone), and a row
    # with nothing behind the mark comes back read.
    def unarchive
      @participant.update!(archived_at: nil)
      row = own_row
      return unless row

      row.lock!
      return unless row.state_archived?

      row.restore_from_archived!
      Notifications::RowEvents.read_up_to!(notification: row, seen_last_post_id: nil) do |locked_row|
        Conversations::UnseenPosts.call(row: locked_row, conversation: @conversation, user: current_user,
                                        read_position: @participant.last_read_position)
      end
    end

    def own_row
      Notification.readable(Notification.where(notifiable: @conversation, recipient_id: current_user.id,
                                               channel: Notifications::Constants::CHANNEL_IN_APP),
                            current_user, @conversation.organisation).first
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
