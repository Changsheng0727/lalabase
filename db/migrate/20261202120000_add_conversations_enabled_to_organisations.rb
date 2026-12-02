# frozen_string_literal: true

# The switch for conversations of one organisation, set by the operator in the
# admin area. Off for every organisation; LALABASE_CONVERSATIONS=1 still switches
# them all on (Conversations.enabled_in?). A constant default adds the column
# without rewriting the table.
class AddConversationsEnabledToOrganisations < ActiveRecord::Migration[8.1]
  def change
    add_column :organisations, :conversations_enabled, :boolean, default: false, null: false
  end
end
