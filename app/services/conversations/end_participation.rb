# frozen_string_literal: true

# Ends one person's participation in one conversation: the ONE step every way
# out of a conversation takes (being removed by a participant,
# Actors::RemoveConversationParticipant; the end of a membership,
# ConversationParticipationRelease).
#
# * The read mark of the person goes into the conversation first
#   (read_by_departed_position, never moved back): how far the people who left
#   had read stays known after their row is gone.
# * The participant row is deleted, never flagged. A reader that forgot a flag
#   would leak; a missing row cannot (Conversation.visible_to).
# * The person's mute goes with it: a subscription names its subject, and the
#   person no longer reads this one.
# * An invitation still pending for this conversation to the person's address
#   (sent by an address the inviter could not tell was theirs) loses this
#   conversation: accepted later, it would bring them back in
#   (Conversations::JoinByInvitation). Its other conversations stay; one left
#   with none is deleted (#revoke_pending_invitations).
# * A system entry says who left and, for a removal, who removed them: ids, no
#   names (ConversationPost). It is no message and notifies nobody. Without an
#   author (the account itself is destroyed: an entry would name a row that is
#   about to go) no entry is written.
#
# Not touched: the person's inbox row about the conversation. It stays stored
# and drops out of every list and count by the read rule
# (Notification.readable), and comes back as read when the person takes part
# again, added or by an invitation (Conversations::ReadLeftRow).
#
# The caller holds the lock of the conversation row (FOR NO KEY UPDATE) inside
# its transaction and has decided that this participation may end. This locks
# the participant row next, the order of every conversation write, then deletes
# the rows that link an invitation to the conversation (the last step of every
# write of an invitation, Conversations::JoinByInvitation). Returns the
# entry, or nil when the person has no row or no entry was written; the caller
# signals the open pages with the entry's position after the commit
# (Conversations::LiveSignal).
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
      revoke_pending_invitations
      return unless @author

      entry = @conversation.conversation_posts.create!(
        organisation: @conversation.organisation, user: @author, subject_user: @user,
        kind: 'system', system_event: @system_event, origin: 'web'
      )
      @conversation.advance_last_post_at!(entry)
      entry
    end

    private

    # The links of this conversation to the person's pending invitations go.
    # An invitation left without a conversation is deleted as well, but never
    # waited for: an acceptance locks the invitation before the conversation,
    # this holds the conversation, and waiting for the invitation here would be
    # the other order. An acceptance that holds one finds nothing to join once
    # this commits.
    def revoke_pending_invitations
      pending = Invitation.pending.where(conversation_only: true).addressed_to_account(@user.id)
      links = @conversation.conversation_invitations.where(invitation_id: pending.select(:id))
      revoked = links.pluck(:invitation_id)
      return if revoked.empty?

      links.delete_all
      emptied = Invitation.where(id: revoked).sent_for_no_conversation.lock('FOR UPDATE SKIP LOCKED').pluck(:id)
      Invitation.where(id: emptied).delete_all
    end

    def fold_read_mark(position)
      return if position <= @conversation.read_by_departed_position

      @conversation.update_columns(read_by_departed_position: position)
    end
  end
end
