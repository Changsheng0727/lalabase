# frozen_string_literal: true

# Where a client wants to hear about new notifications: one Web Push address
# (RFC 8030) per access token. The core posts to it; it never reads from it.
#
# One subscription per token and one per address: the same device signed in
# under another token replaces the old row, so nobody gets the notifications of
# whoever used the device before.
#
# Tenant-free, like personal_access_tokens: a subscription belongs to a person
# and a token, not to an organisation. The foreign keys are those of the other
# tables that hang on a token (personal_access_token_organisations,
# personal_access_token_projects): plain constraints, the model deletes the rows
# with its token and its person.
#
# The address carries the device's identity, so it is stored encrypted and
# compared by its digest. p256dh and auth_secret are the keys of an encrypted
# body; they are written by nobody yet and exist so that step needs no second
# migration.
class CreatePushSubscriptions < ActiveRecord::Migration[8.1]
  def change
    create_table :push_subscriptions, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, foreign_key: true
      t.references :personal_access_token, type: :uuid, null: false, foreign_key: true, index: { unique: true }
      t.text :endpoint, null: false
      # SHA-256 of the address, hex: one subscription per address without
      # reading the encrypted column.
      t.string :endpoint_digest, limit: 64, null: false
      t.string :p256dh
      t.text :auth_secret
      t.datetime :last_delivered_at
      t.integer :failed_attempts, null: false, default: 0
      t.datetime :first_failed_at
      t.timestamps

      t.index :endpoint_digest, unique: true
    end
  end
end
