# frozen_string_literal: true

# The deliveries of the repository webhook that were processed, one row per GitHub
# delivery id (X-GitHub-Delivery). The unique index on (repository_id, delivery_id) is
# the dedupe: GitHub redelivers a push with the same id, and a second row for it is
# refused, so the push enqueues one reindex however often it arrives.
#
# No tenant column: a webhook runs without a tenant, and the repository is the only
# scope. A deleted repository takes its rows along (on_delete: :cascade).
class CreateWebhookDeliveries < ActiveRecord::Migration[8.1]
  def up
    # No created_at/updated_at: received_at is the one moment of a row, which is written
    # once and never changed.
    create_table :webhook_deliveries, id: :uuid do |t| # rubocop:disable Rails/CreateTableWithTimestamps
      # No index of its own: the unique index below starts with it.
      t.references :repository, type: :uuid, null: false, index: false,
                                foreign_key: { to_table: :project_repositories, on_delete: :cascade }
      t.string :delivery_id, null: false
      t.string :event, null: false
      t.datetime :received_at, null: false
      t.index %i[repository_id delivery_id], unique: true
    end
  end

  def down
    drop_table :webhook_deliveries
  end
end
