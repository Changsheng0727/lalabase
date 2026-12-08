# frozen_string_literal: true

# Both membership models remove rows from the same table. The outstanding
# conversation invitations to the person's address go with the membership, in
# the same transaction.
#
# In two steps, for the order of the locks. Before the membership is deleted,
# its invitations are held (FOR UPDATE, in the order of their ids): an
# invitation row comes before a conversation row wherever a write touches both.
# They are deleted after it, once ConversationParticipationRelease has locked
# the person's conversations and ended each participation, links included
# (Conversations::EndParticipation): deleting an invitation deletes its link
# rows with it, and a link row comes after its conversation, the order in which
# "+ Person" removes somebody. Deleted first, the links of a conversation
# were held before the conversation, and a removal beside "+ Person" removing
# the same person waited for each other
# (spec/services/conversations/membership_end_concurrency_spec.rb). What is
# left to delete then links only conversations the person does not take part
# in.
module ConversationInvitationRevocation
  extend ActiveSupport::Concern

  included do
    before_destroy :revoke_pending_conversation_invitations
    after_destroy :delete_revoked_conversation_invitations
  end

  private

  def revoke_pending_conversation_invitations
    tenant = organisation
    return unless tenant

    @revoked_conversation_invitation_ids = ActsAsTenant.with_tenant(tenant) do
      Invitation.pending.where(conversation_only: true).addressed_to_account(user_id)
                .order(:id).lock('FOR UPDATE').pluck(:id)
    end
  end

  def delete_revoked_conversation_invitations
    ids = @revoked_conversation_invitation_ids
    return if ids.blank?

    ActsAsTenant.with_tenant(organisation) { Invitation.where(id: ids).delete_all }
  end
end
