# frozen_string_literal: true

# Makes the person who accepted an invitation a participant of every
# conversation it was sent for (ConversationInvitation) whose period there still
# ran when it was accepted, and writes a system entry `invitation_accepted` into
# each. The period runs per conversation (ConversationInvitation#sent_at): an
# invitation sent again in one conversation brings its address into that one, not
# into another it was sent for where nobody sent it again. Called by
# Actors::AcceptInvitation inside its transaction, after the invitation was marked
# accepted and the membership exists; it writes nothing without one, as a
# participant row asks for an active member.
#
# The person sees the whole history from here on (K13): reading is the
# participant row and the membership, nothing counts from the moment of joining.
# They start with nothing unread, as somebody added does
# (Actors::AddConversationParticipant): their read mark stands at the entry
# that says they joined.
#
# Lock order: the actor holds the invitation row; this takes each conversation
# row (FOR NO KEY UPDATE, in id order) before its participants, its post and
# the person's notification row, the order of every write of a conversation. Nothing locks a conversation
# first and an invitation after it.
#
# Somebody who already takes part (an existing member invited by an address
# that was hidden from the inviter) gets no second row and no entry. Somebody
# who took part before and was removed finds the inbox row they kept marked
# read (Conversations::ReadLeftRow), as being added again does. A removal takes
# the conversation off the invitations still pending for the removed person
# (Conversations::EndParticipation); one that committed while this waited for
# the conversation's lock is asked again under it (#still_sent?).
#
# No notification row: the entry is no message, and the others see it the
# next time they look. Returns what the open pages are told after the commit:
# one [conversation, position] per entry written (Conversations::LiveSignal).
#
# Entry point: call
module Conversations
  class JoinByInvitation
    SYSTEM_EVENT = 'invitation_accepted'

    def self.call(invitation:, user:)
      new(invitation: invitation, user: user).call
    end

    def initialize(invitation:, user:)
      @invitation = invitation
      @user = user
    end

    def call
      targets = links
      raise Actors::ActorError, I18n.t('flash.accept_invitations.invalid_invitation') if targets.empty?

      targets.filter_map { |link| join_invited_conversation(link) }
    end

    private

    def links
      @invitation.conversation_invitations.running_at(@invitation.accepted_at || Time.current)
                 .joins(:conversation).eager_load(:conversation)
                 .order(:conversation_id).lock('FOR NO KEY UPDATE OF conversations').to_a
    end

    # The target rows are already locked in id order. Each entry takes its own position.
    def join_invited_conversation(link)
      conversation = link.conversation
      return unless still_sent?(link)
      return if conversation.conversation_participants.exists?(user_id: @user.id)

      entry = conversation.conversation_posts.create!(
        organisation: @invitation.organisation, user: @user, subject_user: @user, invitation: @invitation,
        kind: 'system', system_event: SYSTEM_EVENT, origin: 'web'
      )
      conversation.advance_last_post_at!(entry)
      conversation.conversation_participants.create!(
        organisation: @invitation.organisation, user: @user, added_by_id: link.added_by_id,
        last_read_position: entry.position
      )
      Conversations::ReadLeftRow.call(conversation: conversation, user: @user)
      [conversation, entry.position]
    end

    # Whether the link still stands, asked after the lock of its conversation
    # was taken. The statement that took the lock waited for a write that held
    # it, and read the link as it stood before that write: a removal deletes
    # it (Conversations::EndParticipation). A statement of its own reads what
    # was committed.
    def still_sent?(link)
      @invitation.conversation_invitations.exists?(id: link.id)
    end
  end
end
