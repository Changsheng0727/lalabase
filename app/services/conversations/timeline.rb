# frozen_string_literal: true

# The posts of one conversation for one reader, a page at a time, in the order
# of the conversation: the position of a post (ConversationPost.in_order), the
# same order a post is written in and a read is booked by
# (Actors::MarkConversationRead). A page is cut by a position, never by a page
# number and never by a time: a post that arrives while somebody pages moves no
# page boundary, and posts of one instant stand on a page once, in one order.
#
# Three reads, each a page of at most `limit` posts, oldest first:
#   * no cursor: the newest posts (what opening a conversation shows);
#   * before: the posts just before that position (older ones);
#   * after: the posts just behind that position (what came since).
# The cursors are positions the reader was shown (Page#first_position,
# #last_position); 0 is "before the first post". Anything else is refused
# (InvalidCursor), as are both cursors at once.
#
# Who reads is the rule of the conversation: the posts come through
# ConversationPost.visible_to, so somebody who does not read the conversation
# gets an empty page. Whoever reads a conversation reads all of its posts,
# also those written while their membership was not active. The author and the
# text of each post are loaded with the page.
#
# Runs under the tenant of the conversation's organisation.
#
# Entry point: call
module Conversations
  class Timeline
    DEFAULT_LIMIT = 30
    MAX_LIMIT = 100
    # The largest position the column holds.
    MAX_POSITION = (2**63) - 1

    class InvalidCursor < ArgumentError; end

    # The system entries of "+ Person": somebody added somebody, somebody removed
    # somebody.
    PEOPLE_EVENTS = [Actors::AddConversationParticipant::SYSTEM_EVENT,
                     Actors::RemoveConversationParticipant::SYSTEM_EVENT].freeze
    # The system entries after which the people of a conversation are not the
    # ones a page drew: an answer that brings one draws the people again. The
    # end of a membership is one of them; its sentence names one person, so it
    # is no event of "+ Person". So is a successor accepted by the person left
    # alone (Actors::DecideConversationSuccessor), whose sentence names three.
    AUDIENCE_EVENTS = [JoinByInvitation::SYSTEM_EVENT, ConversationParticipationRelease::SYSTEM_EVENT,
                       *PEOPLE_EVENTS, Actors::DecideConversationSuccessor::SYSTEM_EVENT].freeze
    # The entries of somebody leaving: removed by a participant, or the end of
    # their membership. The newest of the AUDIENCE_EVENTS being one of them may
    # name who left in the notice of somebody left alone (_alone) and in its mail
    # (Conversation#departure_that_left_alone).
    LEAVING_EVENTS = [Actors::RemoveConversationParticipant::SYSTEM_EVENT,
                      ConversationParticipationRelease::SYSTEM_EVENT].freeze

    # items: the posts of the page, oldest first (not named `posts`: that word
    # belongs to the comments of a ticket and their guard). older / newer:
    # whether posts stand beyond this page on that side. An `after` page does
    # not ask what lies before it (older is nil), the newest page has nothing
    # behind it.
    Page = Struct.new(:items, :older, :newer, keyword_init: true) do
      def audience_changed?
        items.any? { |post| AUDIENCE_EVENTS.include?(post.system_event) }
      end

      # A message is among the posts: it took the conversation out of the archive
      # of everybody who did not mute it, so an answer draws the reader's own
      # state again (_own_state_updates).
      def message_arrived?
        items.any?(&:message?)
      end

      def first_position = items.first&.position
      def last_position = items.last&.position
      def older? = older.present?
      def newer? = newer.present?
    end

    def self.call(conversation:, user:, before: nil, after: nil, limit: nil)
      new(conversation: conversation, user: user, before: before, after: after, limit: limit).call
    end

    def initialize(conversation:, user:, before: nil, after: nil, limit: nil)
      @conversation = conversation
      @user = user
      @before = cursor(before)
      @after = cursor(after)
      raise InvalidCursor, 'before and after exclude each other' if @before && @after

      @limit = limit.to_i.positive? ? [limit.to_i, MAX_LIMIT].min : DEFAULT_LIMIT
    end

    def call
      @after ? page_after : page_before
    end

    private

    # One more than the page holds says whether posts stand beyond it.
    def page_after
      posts = readable.after_position(@after).in_order.limit(@limit + 1).to_a
      Page.new(items: posts.first(@limit), older: nil, newer: posts.size > @limit)
    end

    def page_before
      scope = @before ? readable.before_position(@before) : readable
      posts = scope.reorder(position: :desc).limit(@limit + 1).to_a
      Page.new(items: posts.first(@limit).reverse, older: posts.size > @limit, newer: !@before.nil?)
    end

    def readable
      ConversationPost.visible_to(@user).where(conversation_id: @conversation.id)
                      .with_rich_text_content.includes(:subject_user, :second_user, user: { avatar_attachment: :blob })
    end

    # nil for none; a whole number from 0 on, as a number or as digits.
    def cursor(value)
      return nil if value.nil? || (value.respond_to?(:empty?) && value.empty?)

      position = value.is_a?(Integer) ? value : Integer(value.to_s, 10, exception: false)
      return position if position && value.to_s.match?(/\A\d+\z/) && position <= MAX_POSITION

      raise InvalidCursor, 'a cursor is the position of a post'
    end
  end
end
