# frozen_string_literal: true

# An app seat records the organisation it was given through. An account admin
# sees and releases the seats of their organisations by this column, not by the
# rows a holder still has somewhere (AppSeats::Reach).
#
# NULL is a seat that is the owner's: every seat given before this column, and
# one whose organisation was deleted. An organisation that moves to another
# account keeps its id here; the admins of what stays reach it no longer.
#
# A column of its own and not an edit of the create migration: that one is on
# main, and databases that ran it would never see an edit.
class AddOrganisationToAppSeats < ActiveRecord::Migration[8.1]
  def change
    add_reference :app_seats, :organisation, type: :uuid, null: true, index: true,
                                             foreign_key: { on_delete: :nullify }
    # The trail names it too, without a foreign key: like every other column
    # of the trail it outlives what it names.
    add_column :app_seat_events, :organisation_id, :uuid
  end
end
