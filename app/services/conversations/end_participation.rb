# frozen_string_literal: true

# Ends one person's participation in one conversation: the ONE step every way
# out of a conversation takes (being removed by a participant today,
# Actors::RemoveConversationParticipant; the end of a membership later).
#
# * The read mark of the person goes into the conversation first
#   (read_by_departed_position, never moved back): how far the people who left
#   had read stays known after their row is gone.
# * The participant row is deleted, never flagged. A reader that forgot a flag
#   would leak; a missing row cannot (Conversation.visible_to).
# * The person's mute goes with it: a subscription names its subject, and the
#   person no longer reads this one.
# * A system entry says who left and, for a removal, who removed them: ids, no
#   names (ConversationPost). It is no message and notifies nobody.
#
# Not touched: the person's inbox row about the conversation. It stays stored
# and drops out of every list and count by the read rule
# (Notification.readable), and comes back as read when the person takes part
# again, added or by an invitation (Conversations::ReadLeftRow).
#
# The caller holds the lock of the conversation row (FOR NO KEY UPDATE) inside
# its transaction and has decided that this participation may end. This locks
# the participant row next, the order of every conversation write. Returns the
# entry, or nil when the person has no row; the caller signals the open pages
# with the entry's position after the commit (Conversations::LiveSignal).
#
# Entry point: call
module Conversations
  class EndParticipation
    def self.call(conversation:, user:, system_event:, author:)
      new(conversation: conversation, user: user, system_event: system_event, author: author).call
    end

    def initialize(conversation:, user:, system_event:, author:)
      @conversation = conversation
      @user = user
      @system_event = system_event
      @author = author
    end

    def call
      participant = @conversation.conversation_participants.lock.find_by(user_id: @user.id)
      return unless participant

      fold_read_mark(participant.last_read_position)
      participant.destroy!
      @conversation.notification_subscriptions.where(user_id: @user.id).delete_all
      entry = @conversation.conversation_posts.create!(
        organisation: @conversation.organisation, user: @author, subject_user: @user,
        kind: 'system', system_event: @system_event, origin: 'web'
      )
      @conversation.advance_last_post_at!(entry)
      entry
    end

    private

    def fold_read_mark(position)
      return if position <= @conversation.read_by_departed_position

      @conversation.update_columns(read_by_departed_position: position)
    end
  end
end
