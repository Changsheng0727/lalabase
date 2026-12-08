# frozen_string_literal: true

# Conversations::MailSweepJob looks every ten minutes for what the mail about
# new messages lost on its way: open mail clocks that started long ago
# (conversation_participants.mail_open_since), and queued email rows of that
# mail that never reached EmailDeliveryJob. Both are few among many rows (most
# participants have no open clock; a queued email row of this type lives
# minutes), so each index holds only them.
#
# Concurrent, so the running app is not blocked while the indexes build.
class AddMailSweepIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :conversation_participants, :mail_open_since,
              name: 'index_conversation_participants_on_open_mail_clock',
              where: 'mail_open_since IS NOT NULL',
              algorithm: :concurrently
    add_index :notifications, :created_at,
              name: 'index_notifications_on_queued_conversation_mail',
              where: "event_type = 'conversation_posted' AND channel = 'email' AND state = 'queued'",
              algorithm: :concurrently
  end
end
