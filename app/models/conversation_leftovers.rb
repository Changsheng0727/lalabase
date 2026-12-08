# frozen_string_literal: true

# Participant rows whose person has no membership row in the organisation of
# the row: left behind by a membership that ended before its end ended the
# participations (ConversationParticipationRelease), or written by an add
# that read the membership just before a removal committed. They open nothing
# (Conversation.visible_to asks for an active membership), and
# Conversations::AloneSweepJob ends them with the step of the end of a
# membership, whatever the switch of the conversations says: who reads is a
# rule of the data.
#
# A read of the system, across the organisations, and nobody's. It lives
# beside the models for the reason ConversationAloneSpells gives.
#
# Entry point: owners
class ConversationLeftovers
  # The pairs [organisation, user_id] that have such rows, at most `limit`,
  # the oldest row first. An organisation whose row is gone has nothing to end
  # under (its conversations went with it) and is left out.
  def self.owners(limit:)
    ActsAsTenant.without_tenant do
      pairs = ConversationParticipant.where(without_membership)
                                     .group(:organisation_id, :user_id)
                                     .order(Arel.sql('MIN(conversation_participants.created_at)'))
                                     .limit(limit).pluck(:organisation_id, :user_id)
      organisations = Organisation.where(id: pairs.map(&:first)).index_by(&:id)
      pairs.filter_map { |organisation_id, user_id| [organisations[organisation_id], user_id] if organisations[organisation_id] }
    end
  end

  def self.without_membership
    Membership.where('memberships.user_id = conversation_participants.user_id')
              .where('memberships.organisation_id = conversation_participants.organisation_id')
              .arel.exists.not
  end
  private_class_method :without_membership
end
