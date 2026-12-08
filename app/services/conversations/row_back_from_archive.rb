# frozen_string_literal: true

# Brings a person's archived inbox row about a conversation back as their read
# mark leaves it: unread while a message of others on it stands behind the mark
# (Conversations::UnseenPosts, the cut of a read,
# Notifications::RowEvents.read_up_to!), read when none does. The one step of
# both ways out of the archive: taken out by hand
# (Actors::ArchiveConversation#unarchive), and brought back by a new message
# (Notifications::ConversationNotifier, which folds the message in after it).
# Brought back by a message, the row stood for that message alone until
# 2026-12-08, and what the person had not read before the archive dropped out
# of their count.
#
# The caller holds the lock of the conversation row and of the notification
# row, and names the person's read mark (ConversationParticipant
# #last_read_position). A row that is not archived is left as it is. Returns
# whether the row came back.
#
# Entry point: call
module Conversations
  class RowBackFromArchive
    def self.call(row:, conversation:, user:, read_position:)
      new(row: row, conversation: conversation, user: user, read_position: read_position).call
    end

    def initialize(row:, conversation:, user:, read_position:)
      @row = row
      @conversation = conversation
      @user = user
      @read_position = read_position
    end

    def call
      return false unless @row.state_archived?

      @row.restore_from_archived!
      Notifications::RowEvents.read_up_to!(notification: @row, seen_last_post_id: nil) do |locked_row|
        Conversations::UnseenPosts.call(row: locked_row, conversation: @conversation, user: @user,
                                        read_position: @read_position)
      end
      true
    end
  end
end
