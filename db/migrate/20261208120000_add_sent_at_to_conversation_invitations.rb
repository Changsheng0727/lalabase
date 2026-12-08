# frozen_string_literal: true

# The moment an invitation was sent for one conversation (the start that named the
# address, or "Erneut einladen" in that conversation). One invitation can be sent for
# several conversations, and its period runs per conversation from this moment:
# accepting it joins the conversations whose period still runs
# (Conversations::JoinByInvitation), and the line of a conversation says until when its
# own period runs.
#
# A row that exists was sent when it was made. The table is small (it came with the
# acceptance, the day before), so the fill and the NOT NULL run here.
class AddSentAtToConversationInvitations < ActiveRecord::Migration[8.1]
  def up
    add_column :conversation_invitations, :sent_at, :datetime
    execute 'UPDATE conversation_invitations SET sent_at = created_at'
    change_column_null :conversation_invitations, :sent_at, false
  end

  def down
    remove_column :conversation_invitations, :sent_at
  end
end
