# frozen_string_literal: true

# App seats of a billing account: the contract that books a number of seats, who
# holds one, and the trail of both. Tenant-free like accounts: all four sit above
# the organisations.
class CreateAppSeats < ActiveRecord::Migration[8.1]
  def change
    create_table :app_seat_contracts, id: :uuid do |t|
      # A contract has no meaning without its account, so it goes with it. The
      # trail below keeps what was booked.
      t.references :account, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.integer :seats, null: false
      t.datetime :starts_at, null: false
      # The first moment the contract no longer holds. NULL: it runs until an
      # operator ends it.
      t.datetime :ends_at
      t.datetime :revoked_at
      t.string :note, limit: 255
      t.string :granted_by_email, null: false
      t.string :revoked_by_email
      t.timestamps

      t.index %i[account_id starts_at], name: 'index_app_seat_contracts_on_account_and_start'
      t.check_constraint 'seats >= 1', name: 'app_seat_contracts_seats_at_least_one'
      t.check_constraint 'ends_at IS NULL OR ends_at > starts_at', name: 'app_seat_contracts_ends_after_start'
      t.check_constraint '(revoked_at IS NULL) = (revoked_by_email IS NULL)', name: 'app_seat_contracts_revoked_by'
    end

    # Append-only. No foreign key on purpose: the trail outlives the contract and
    # the account it speaks of, and names the account as it was called.
    create_table :app_seat_contract_events, id: :uuid do |t|
      t.uuid :contract_id, null: false
      t.uuid :account_id, null: false
      t.string :account_name, null: false
      t.string :action, null: false
      t.string :operator_email, null: false
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false

      t.index %i[account_id created_at], name: 'index_app_seat_contract_events_on_account_and_time'
      t.index :contract_id
      t.check_constraint "action IN ('granted', 'end_changed', 'seats_changed', 'revoked')",
                         name: 'app_seat_contract_events_action'
    end

    # Who holds a seat. Releasing a seat deletes its row: there is no flag a
    # reader could forget to ask.
    create_table :app_seats, id: :uuid do |t|
      t.references :account, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :user, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :assigned_by, type: :uuid, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :created_at, null: false

      t.index %i[account_id user_id], unique: true
    end

    # Append-only, without foreign keys for the same reason as the contract trail.
    # Exactly one of the two says who acted: a person of the account, or an operator.
    create_table :app_seat_events, id: :uuid do |t|
      t.uuid :account_id, null: false
      t.uuid :user_id, null: false
      t.string :action, null: false
      t.uuid :acted_by_id
      t.string :operator_email
      t.datetime :created_at, null: false

      t.index %i[account_id created_at], name: 'index_app_seat_events_on_account_and_time'
      t.index :user_id
      t.check_constraint "action IN ('assigned', 'released')", name: 'app_seat_events_action'
      t.check_constraint '(acted_by_id IS NULL) <> (operator_email IS NULL)', name: 'app_seat_events_one_actor'
    end
  end
end
