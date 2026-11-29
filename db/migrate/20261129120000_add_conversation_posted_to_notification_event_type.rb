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
end
