# frozen_string_literal: true

# The newest message of each of some conversations, as a list names it under a
# conversation: its text cut to one line, who wrote it, and whether that was the reader.
# { conversation_id => Line } for the conversations among `conversation_ids` that have a
# message the reader reads.
# Entry point: call
#
# Only through the read rule (ConversationPost.visible_to): a conversation the person does
# not read has no line. One statement for all the ids and one for their authors, never one
# per conversation, under the tenant of the caller. Every list that names the last message
# of a conversation reads it here, so the read and the cut have one home: the rows of an
# inbox (Conversations::RowFacts) and the list of the conversations themselves. The words
# around a line ("Du: ...", "<name>: ...") are ConversationsHelper#conversation_last_line.
module Conversations
  class LastMessages
    # text: the message, cut to ConversationPost::LAST_LINE_LENGTH with "…" where it was
    # cut, or nil for a message without text. author: the account that wrote it, nil once
    # that account was erased. own: the reader wrote it.
    Line = Data.define(:text, :author, :own)

    def self.call(user:, conversation_ids:)
      new(user: user, conversation_ids: conversation_ids).call
    end

    def initialize(user:, conversation_ids:)
      @user = user
      @conversation_ids = Array(conversation_ids)
    end

    def call
      return {} if @user.nil? || @conversation_ids.empty?

      ConversationPost.visible_to(@user).newest_messages(@conversation_ids).preload(:user)
                      .to_h { |post| [post.conversation_id, line(post)] }
    end

    private

    def line(post)
      Line.new(text: cut(post.last_line.presence), author: post.user, own: post.user_id == @user.id)
    end

    # A line longer than LAST_LINE_LENGTH (the database hands one character more) ends in
    # "…" where it was cut, so a cut line never reads as the whole message. The cut falls
    # between characters as the reader sees them (grapheme clusters: a flag, a joined
    # emoji, a letter with its accent), never inside one; the lengths count code points,
    # as the database does.
    def cut(text)
      return text unless text && text.length > ConversationPost::LAST_LINE_LENGTH

      kept = +''
      text.each_grapheme_cluster do |character|
        break if kept.length + character.length > ConversationPost::LAST_LINE_LENGTH - 1

        kept << character
      end
      "#{kept}…"
    end
  end
end
