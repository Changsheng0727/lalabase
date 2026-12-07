# frozen_string_literal: true

# Both membership models remove rows from the same table. Revoke outstanding
# conversation invitations before deleting the membership, in the same transaction.
module ConversationInvitationRevocation
  extend ActiveSupport::Concern

  included do
    before_destroy :revoke_pending_conversation_invitations
  end

  private

  def revoke_pending_conversation_invitations
    tenant = organisation
    return unless tenant

    ActsAsTenant.with_tenant(tenant) do
      Invitation.pending.where(conversation_only: true)
                .where('LOWER(BTRIM(email, ?)) IN (?)', " \t\n\v\f\r", User.unscoped.where(id: user_id).select(:email))
                .delete_all
    end
  end
end
