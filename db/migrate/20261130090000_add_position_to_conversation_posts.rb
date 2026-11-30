# frozen_string_literal: true

# The order of the posts of a conversation becomes a number of its own: 1, 2, 3
# in each conversation, handed out by a counter on the conversation row
# (Conversation.take_post_position!), and how far a participant has read is
# that number (last_read_position), not a time.
#
# Until now the order was created_at and the read mark the created_at of the
# post a reader was shown. Two posts of one instant were one post to that
# mark, and a post stamped by a slower clock stood before a mark that had
# passed it: both counted as read without ever being shown.
#
# * conversations.last_post_position: the counter, and the position of the
#   newest post. Taking a position updates this row, so it holds the row's
#   lock until its transaction ends: positions are given in the order the
#   posts commit, whatever a writer remembered to lock.
# * conversation_posts.position: not null, unique per conversation. The index
#   on (conversation_id, position) is the order of every read of the posts and
#   replaces the one on (conversation_id, created_at), which nothing reads.
# * conversation_participants.last_read_position: 0 means nothing read.
#   last_read_at stays in the table and is ignored by the model
#   (ConversationParticipant.ignored_columns); a later migration drops it.
#
# One transaction, no concurrent build: the three tables are empty wherever
# conversations are switched off, which is every instance until the first
# screen is released, and small anywhere else. The rows of a development or
# staging database are numbered here by (created_at, id), the order they had,
# because the column cannot be not null and unique without it.
class AddPositionToConversationPosts < ActiveRecord::Migration[8.1]
  def up
    add_column :conversations, :last_post_position, :bigint, null: false, default: 0
    add_column :conversation_posts, :position, :bigint
    add_column :conversation_participants, :last_read_position, :bigint, null: false, default: 0

    number_existing_posts
    carry_read_marks_over

    change_column_null :conversation_posts, :position, false
    add_check_constraint :conversation_posts, 'position > 0', name: 'conversation_posts_position_positive'
    add_index :conversation_posts, %i[conversation_id position], unique: true
    remove_index :conversation_posts, column: %i[conversation_id created_at]
  end

  def down
    add_index :conversation_posts, %i[conversation_id created_at]
    remove_index :conversation_posts, column: %i[conversation_id position]
    remove_check_constraint :conversation_posts, name: 'conversation_posts_position_positive'
    restore_read_times
    remove_column :conversation_participants, :last_read_position
    remove_column :conversation_posts, :position
    remove_column :conversations, :last_post_position
  end

  private

  def number_existing_posts
    execute(<<~SQL.squish)
      UPDATE conversation_posts SET position = numbered.position
      FROM (
        SELECT id, ROW_NUMBER() OVER (PARTITION BY conversation_id ORDER BY created_at, id) AS position
        FROM conversation_posts
      ) numbered
      WHERE conversation_posts.id = numbered.id
    SQL
    execute(<<~SQL.squish)
      UPDATE conversations SET last_post_position = newest.position
      FROM (SELECT conversation_id, MAX(position) AS position FROM conversation_posts GROUP BY conversation_id) newest
      WHERE conversations.id = newest.conversation_id
    SQL
  end

  # A read mark was the time of the newest post shown: every post up to that
  # time counted as read, so the mark becomes the highest position among them.
  def carry_read_marks_over
    execute(<<~SQL.squish)
      UPDATE conversation_participants SET last_read_position = seen.position
      FROM (
        SELECT participant.id, MAX(post.position) AS position
        FROM conversation_participants participant
        JOIN conversation_posts post
          ON post.conversation_id = participant.conversation_id AND post.created_at <= participant.last_read_at
        GROUP BY participant.id
      ) seen
      WHERE conversation_participants.id = seen.id
    SQL
  end

  def restore_read_times
    execute(<<~SQL.squish)
      UPDATE conversation_participants SET last_read_at = post.created_at
      FROM conversation_posts post
      WHERE post.conversation_id = conversation_participants.conversation_id
        AND post.position = conversation_participants.last_read_position
    SQL
  end
end
