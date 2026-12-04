# frozen_string_literal: true

# The language an invitation is written and shown in (see Invitation). Empty for
# every invitation sent before: those follow the language of the request, as before.
# No check in the database: the list of languages is configuration.
class AddLocaleToInvitations < ActiveRecord::Migration[8.1]
  def change
    add_column :invitations, :locale, :string
  end
end
