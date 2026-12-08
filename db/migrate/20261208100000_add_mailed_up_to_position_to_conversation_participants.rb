# frozen_string_literal: true

# How far the mails about a conversation have gone for one participant: the
# position of the newest post a mail carried (0: none yet). A later mail carries
# only posts behind it, so no post is mailed twice.
#
# A position and not a time, like the read mark beside it
# (conversation_participants.last_read_position): the order of a conversation's
# posts is their position (Conversation.take_post_position!), and two posts of
# one instant are two posts.
#
# mailed_until, the time the table was created with for this, was never written.
# It stays in the table and is ignored by the model
# (ConversationParticipant.ignored_columns); a later migration drops it.
#
# One step with the default: a constant default on a new column is a
# metadata-only change in PostgreSQL (no rewrite of the table, no long lock),
# and NOT NULL holds at once because every row reads the default.
class AddMailedUpToPositionToConversationParticipants < ActiveRecord::Migration[8.1]
  def change
    add_column :conversation_participants, :mailed_up_to_position, :bigint, null: false, default: 0
  end
end
