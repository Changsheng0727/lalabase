# frozen_string_literal: true

class IdentifyConversationInvitationsAndGuestRoles < ActiveRecord::Migration[8.1]
  def change
    add_column :invitations, :conversation_only, :boolean, null: false, default: false
    reversible do |dir|
      dir.up do
        # Earlier pending tokens could be copied by organisation administrators.
        # Resending by email delivers the replacement through the intended channel.
        execute <<~SQL
          UPDATE invitations SET conversation_only = TRUE,
            token = CASE WHEN accepted_at IS NULL THEN replace(gen_random_uuid()::text, '-', '') ELSE token END
          WHERE id IN (SELECT invitation_id FROM conversation_invitations)
        SQL
      end
    end

    # A title alone cannot tell us whether an existing role is safe to grant.
    add_column :roles, :guest, :boolean, null: false, default: false
    add_check_constraint :roles, "NOT guest OR (title = 'guest' AND NOT billable AND NOT is_default)",
                         name: 'roles_guest_state'
  end
end
