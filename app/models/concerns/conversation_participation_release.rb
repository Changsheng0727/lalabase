# frozen_string_literal: true

# The end of a membership ends the person's participations in the
# conversations of that organisation, each through the one step out
# (Conversations::EndParticipation) with a system entry `membership_ended`.
# A participant row is only ever written for an active member; one that
# outlived its membership would open the conversations again the day the person
# is invited back.
#
# A concern because two classes write the memberships table without sharing a
# save cycle: ::Membership (RemoveMembershipService, the account erasure, the
# dependent destroy of an organisation or a user) and Admin::Membership (the
# operator's removal and erasure, the dependent destroy of an admin user or a
# role). Both include it, after ConversationInvitationRevocation: the person's
# invitations are held first, as an invitation row comes before a conversation
# row wherever a write touches both, and deleted after the membership, once the
# links of these conversations went here.
# spec/models/admin_twin_concern_parity_guard_spec.rb keeps the pair.
#
# * before_destroy: every path that removes the row, because none of them is
#   named. The entry is the person's own (they are its author and its subject):
#   no admin takes part in the conversation, and the operator's path has no
#   user at all. When the account itself is destroyed (the dependent destroy of
#   a user), its rows end without an entry: an entry names its author, and the
#   author's row is about to go.
# * after_create: a membership that begins has no participation. A row that
#   stands when the membership is created was left by an earlier one (an add
#   that read the membership just before a removal committed writes a row the
#   removal never saw), and ends here, before it could open anything.
#   Actors::AcceptInvitation creates the membership before
#   Conversations::JoinByInvitation writes the rows of the acceptance, so this
#   never ends a row the acceptance just made.
# * Deactivating ends nothing: the row stays, and the read rule hides the
#   conversation until the membership is active again.
#
# Who reads is a rule of the data: the switch of the conversations is not
# asked. The step runs under the tenant of the membership's organisation
# (none: nothing to do), whatever tenant the caller set.
#
# Lock order of a removal: the account (shared, PersonLinkRelease), the
# person's pending invitations (held by ConversationInvitationRevocation), the
# conversations of the person in the order of their ids (FOR NO KEY UPDATE),
# each participant row and the links of that conversation (EndParticipation),
# the DELETE of the membership, then of the invitations with the links left.
# ⚠️ Two known exceptions, each a transaction that locks more than one run in
# the order of the ids. An acceptance that finds rows an earlier membership
# left locks their conversations here (after_create), then the conversations
# it joins (Conversations::JoinByInvitation); it needs a row left by an add
# beside a removal. A destroy that takes several memberships in one
# transaction (an operator's role or an organisation, dependent: :destroy)
# runs this step per membership; no page does that today (a role with members
# cannot be deleted, an organisation not at all). Beside the end of another
# membership whose person takes part in conversations of two such runs,
# PostgreSQL ends one of the two writes with a deadlock. A failure of the
# step rolls the removal back. The open pages are told after the outermost commit
# (Conversations::LiveSignal, which reports a failed transport and never
# raises it): registered here, not as a commit callback by name, which
# SeatEventRecording warns about.
module ConversationParticipationRelease
  extend ActiveSupport::Concern

  SYSTEM_EVENT = 'membership_ended'

  included do
    before_destroy :end_conversation_participations
    after_create :end_conversation_participations_left_behind
  end

  # Ends every participation of the account `user_id` in the conversations of
  # `organisation`, each with an entry written as the person (`entry: false`:
  # without one). The one step of this concern, also for the rows a membership
  # left behind (Conversations::AloneSweepJob). Returns the entries written.
  #
  # An erased account (a users row with deleted_at) ends its rows without an
  # entry: nobody reads as that account any more, and an entry would name it.
  # Such rows are left behind by memberships that ended before this step
  # existed; the sweep finds them and must not meet them again at every run.
  #
  # Every membership that is created or removed asks, so the common case (no
  # conversation of the person in this organisation) is one existence check and
  # nothing else.
  def self.release(organisation:, user_id:, entry: true)
    return [] unless organisation

    ActsAsTenant.with_tenant(organisation) do
      next [] unless ConversationParticipant.where(user_id: user_id).exists?

      person = ::User.find_by(id: user_id) || ::User.deleted.find_by(id: user_id)
      next [] unless person

      entry &&= person.deleted_at.nil?

      ids = ConversationParticipant.where(user_id: person.id).pluck(:conversation_id)
      conversations = Conversation.where(id: ids).order(:id).lock('FOR NO KEY UPDATE').preload(:organisation).to_a
      entries = conversations.filter_map do |conversation|
        Conversations::EndParticipation.call(conversation: conversation, user: person, system_event: SYSTEM_EVENT,
                                             author: (person if entry))
      end
      signal_after_commit(entries)
      entries
    end
  end

  # The signal of every entry, after the outermost transaction commits; never
  # when it rolls back.
  def self.signal_after_commit(entries)
    signals = entries.map { |each| [each.conversation_id, each.position, each.conversation.organisation] }
    return if signals.empty?

    ActiveRecord.after_all_transactions_commit do
      signals.each do |conversation_id, position, organisation|
        Conversations::LiveSignal.call(conversation_id: conversation_id, position: position, organisation: organisation)
      end
    end
  end
  private_class_method :signal_after_commit

  private

  def end_conversation_participations
    ConversationParticipationRelease.release(organisation: organisation, user_id: user_id, entry: !account_destroyed?)
  end

  def end_conversation_participations_left_behind
    ConversationParticipationRelease.release(organisation: organisation, user_id: user_id)
  end

  # This membership goes because its account is destroyed (the dependent
  # destroy of a user or an admin user), not because the membership ends.
  def account_destroyed?
    destroyed_by_association&.active_record&.table_name == 'users'
  end
end
