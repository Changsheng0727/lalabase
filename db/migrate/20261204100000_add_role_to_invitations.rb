# frozen_string_literal: true

# An invitation can name the role the person gets on acceptance. Empty means "as
# before": the organisation's default role. A role that is deleted leaves the
# invitation without one (the application refuses to delete a role that pending
# invitations carry; the foreign key is the net behind that).
class AddRoleToInvitations < ActiveRecord::Migration[8.1]
  def change
    add_reference :invitations, :role, type: :uuid, null: true, index: true,
                                       foreign_key: { on_delete: :nullify }
  end
end
