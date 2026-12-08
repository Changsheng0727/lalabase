# frozen_string_literal: true

# How far the people who left a conversation had read, as a position of the
# conversation's order (conversation_posts.position). A participation that ends
# folds its read mark in here (Conversations::EndParticipation), so the read
# marks of the people who left are not lost with their rows. The older
# read_by_departed_until counted in time, which the conversation no longer
# orders by; it was never written and is ignored by the model.
#
# A constant default adds the column without rewriting the table (PostgreSQL 11
# and later; the schema's vector extension needs a newer one), so one step holds
# no long lock.
class AddReadByDepartedPositionToConversations < ActiveRecord::Migration[8.1]
  def change
    add_column :conversations, :read_by_departed_position, :bigint, default: 0, null: false
  end
end
