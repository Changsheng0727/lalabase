# frozen_string_literal: true

# A post in a conversation notifies each other participant through ONE in-app
# row per conversation, folded while it is unread and opened again once it was
# read (Notifications::ConversationNotifier). Adds the event type to the shared
# PG enum (notification_preferences.event_type uses it too) and a partial unique
# index that holds the rule in the schema: at most one unread in-app row per
# recipient and conversation. Concurrent, so the running app is not blocked
# while the index builds; ADD VALUE and a concurrent index both run outside a
# transaction.
class AddConversationPostedToNotificationEventType < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_NAME = 'index_notifications_one_unread_conversation_row'

  def up
    execute <<-SQL
      ALTER TYPE notification_event_type ADD VALUE IF NOT EXISTS 'conversation_posted' AFTER 'tickets_bulk_deleted';
    SQL
    drop_if_invalid
    add_index :notifications, %i[recipient_id notifiable_id],
              name: INDEX_NAME, unique: true, algorithm: :concurrently, if_not_exists: true,
              where: "notifiable_type = 'Conversation' AND channel = 'in_app' " \
                     "AND state IN ('queued', 'sent', 'delivered')"
  end

  # Raises before it touches anything: outside a transaction a dropped index
  # would stay dropped while the version stays recorded.
  def down
    raise ActiveRecord::IrreversibleMigration, 'Cannot remove enum values from PostgreSQL enums'
  end

  private

  # An interrupted concurrent build leaves a named index that IF NOT EXISTS
  # would skip, even when it does not enforce uniqueness. Keep valid indexes.
  def drop_if_invalid
    invalid = select_value(<<~SQL.squish)
      SELECT NOT i.indisvalid FROM pg_index i
      JOIN pg_class c ON c.oid = i.indexrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE c.relname = #{quote(INDEX_NAME)} AND n.nspname = ANY (current_schemas(false))
    SQL
    execute("DROP INDEX CONCURRENTLY IF EXISTS #{quote_table_name(INDEX_NAME)}") if invalid
  end
end
