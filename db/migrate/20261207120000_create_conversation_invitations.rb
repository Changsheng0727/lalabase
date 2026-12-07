# frozen_string_literal: true

# The conversations an invitation was sent for (P8 of the conversations plan).
# Accepting the invitation makes the invited person a participant of each of
# them (Actors::AcceptInvitation). Purely additive.
#
# The rows go with the conversation and with the invitation (a withdrawn
# invitation brings nobody in). Who sent it stays a reference that an erased
# account empties.
class CreateConversationInvitations < ActiveRecord::Migration[8.1]
  def change
    create_table :conversation_invitations, id: :uuid do |t|
      t.references :organisation, type: :uuid, null: false, index: true,
                                  foreign_key: { on_delete: :cascade }
      t.references :conversation, type: :uuid, null: false, index: false,
                                  foreign_key: { on_delete: :cascade }
      t.references :invitation, type: :uuid, null: false, index: true,
                                foreign_key: { on_delete: :cascade }
      t.references :added_by, type: :uuid, null: true, index: false,
                              foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end
    add_index :conversation_invitations, %i[conversation_id invitation_id],
              unique: true, name: 'index_conversation_invitations_on_conversation_and_invitation'
  end
end
