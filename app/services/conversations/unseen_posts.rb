# frozen_string_literal: true

# What a person's inbox row about a conversation still stands for behind their
# read mark: the messages of others on the row (its post_ids, the posts that
# actually notified this recipient; the order alone would also count posts
# skipped while their membership was inactive) that come after the mark, in
# the order of the conversation. The cut Notifications::RowEvents.read_up_to!
# makes, for its two callers: a read (Actors::MarkConversationRead) and a row
# brought back from the archive (Conversations::RowBackFromArchive, by hand or
# by a new message).
#
# A row written before rows recorded their posts (until 2026-11-29) names
# none and stands for nothing unread here: it never raises, because a post
# that brings an archived row back asks this inside its own transaction.
#
# Only ids, the first timestamp and the authors cross the database boundary:
# never post bodies or an ActiveRecord object for every unread message. Read
# through ConversationPost.visible_to. The caller holds the lock of the row.
#
# Entry point: call
module Conversations
  class UnseenPosts
    # What is read of the unseen posts, each list in the order of the conversation.
    IDS = Arel.sql('ARRAY_AGG(conversation_posts.id ORDER BY conversation_posts.position)')
    TIMES = Arel.sql('ARRAY_AGG(conversation_posts.created_at ORDER BY conversation_posts.position)')
    AUTHORS = Arel.sql('ARRAY_AGG(conversation_posts.user_id ORDER BY conversation_posts.position)')
    private_constant :IDS, :TIMES, :AUTHORS

    def self.call(row:, conversation:, user:, read_position:)
      new(row: row, conversation: conversation, user: user, read_position: read_position).call
    end

    def initialize(row:, conversation:, user:, read_position:)
      @row = row
      @conversation = conversation
      @user = user
      @read_position = read_position
    end

    # { post_ids:, first_event_at:, actor_ids: }, the shape read_up_to! takes.
    def call
      ids, times, authors = ConversationPost.visible_to(@user).where(conversation_id: @conversation.id)
                                            .where(id: Array(@row.payload['post_ids']), kind: 'message')
                                            .where.not(user_id: @user.id)
                                            .after_position(@read_position)
                                            .pick(IDS, TIMES, AUTHORS)
      { post_ids: Array(ids), first_event_at: Array(times).first, actor_ids: Array(authors).uniq }
    end
  end
end
