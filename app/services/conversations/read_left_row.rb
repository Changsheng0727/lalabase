# frozen_string_literal: true

# Marks read the inbox row a person kept from an earlier participation in a
# conversation, when they take part again: the one step of both ways back in,
# being added (Actors::AddConversationParticipant) and accepting an invitation
# sent for the conversation (Conversations::JoinByInvitation).
#
# A participation that ends leaves the person's row stored, unread when a
# message was (Conversations::EndParticipation): the read rule hides it while
# the person takes no part. Taking part again opens it, and without this step
# it would come back with the old count and the ids of posts from before. Read,
# it stays where it is; the next message brings it back as for everybody. An
# archived row stays archived (Notification#mark_as_read! leaves it): the next
# message brings it back as the new read mark leaves it
# (Conversations::RowBackFromArchive), so the posts from before count for nothing.
#
# The row is found through the inbox rule (Notification.readable), which the
# participant row the caller just wrote opens. The caller holds the lock of the
# conversation row and wrote the participant row; this locks the notification
# row last, the order of every write of a conversation.
module Conversations
  class ReadLeftRow
    def self.call(conversation:, user:)
      new(conversation: conversation, user: user).call
    end

    def initialize(conversation:, user:)
      @conversation = conversation
      @user = user
    end

    def call
      row = Notification.readable(Notification.where(notifiable: @conversation, recipient_id: @user.id,
                                                     channel: Notifications::Constants::CHANNEL_IN_APP),
                                  @user, @conversation.organisation).first
      return unless row

      row.lock!
      row.mark_as_read!
    end
  end
end
