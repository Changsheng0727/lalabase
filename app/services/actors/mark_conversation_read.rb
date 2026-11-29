# frozen_string_literal: true

module Actors
  # Books that a person read a conversation up to one message (up_to, the id
  # of the newest message they were shown).
  #
  # Under the lock of the conversation row (taken first, as in every write of
  # a conversation): the person must read the conversation
  # (ConversationPolicy#read?), and up_to must be a message of THIS
  # conversation the person reads (ConversationPost.visible_to). Their read
  # mark (last_read_position) moves forward to the position of that message,
  # never back. Their inbox row is read only as far as what was shown: when
  # later messages of others stand on it, it stays unread and counts those
  # (RowEvents.read_up_to!). A row that is gone leaves nothing to do.
  #
  # "Later" is the order of the conversation, the position of a post
  # (Conversation.take_post_position!), never its time: two messages of one
  # instant are two messages, and a message that arrives after a read is behind
  # the mark whatever its clock says. The cut is the mark after it moved, so a
  # read that names an older message than one already read (a second tab, a
  # request that arrives late) puts nothing back among the unread.
  class MarkConversationRead < BaseActor
    # What is read of the unseen posts, each list in the order of the conversation.
    UNSEEN_IDS = Arel.sql('ARRAY_AGG(conversation_posts.id ORDER BY conversation_posts.position)')
    UNSEEN_TIMES = Arel.sql('ARRAY_AGG(conversation_posts.created_at ORDER BY conversation_posts.position)')
    UNSEEN_AUTHORS = Arel.sql('ARRAY_AGG(conversation_posts.user_id ORDER BY conversation_posts.position)')
    private_constant :UNSEEN_IDS, :UNSEEN_TIMES, :UNSEEN_AUTHORS

    def initialize(conversation:, current_user:, up_to:)
      super()
      @conversation = conversation
      @current_user = current_user
      @up_to = up_to
    end

    def record
      @participant
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).read?

        shown_id, shown = readable_posts.where(id: @up_to.to_s).pick(:id, :position) || refuse!(:invalid_post)
        @participant = @conversation.conversation_participants.find_by!(user_id: current_user.id)
        move_read_mark(shown)
        read_row(shown_id)
      end
    end

    private

    def readable_posts
      ConversationPost.visible_to(current_user).where(conversation_id: @conversation.id)
    end

    def move_read_mark(shown)
      return if @participant.last_read_position >= shown

      @participant.update!(last_read_position: shown)
    end

    # The person's own row, through the inbox rule. It stands for the messages
    # of others that actually notified this recipient; the order alone would
    # also count posts skipped while their membership was inactive. Read the
    # remaining metadata only after RowEvents locks and checks the current row.
    def read_row(shown_id)
      row = Notification.readable(Notification.where(notifiable: @conversation, recipient_id: current_user.id,
                                                     channel: Notifications::Constants::CHANNEL_IN_APP),
                                  current_user, @conversation.organisation).first
      return unless row

      Notifications::RowEvents.read_up_to!(notification: row, seen_last_post_id: shown_id) do |locked_row|
        unseen_metadata(locked_row)
      end
    end

    # Only ids, the first timestamp and authors cross the database boundary:
    # never post bodies or an ActiveRecord object for every unread message.
    # In the order of the conversation, behind the read mark.
    def unseen_metadata(row)
      ids, times, authors = readable_posts.where(id: row.payload.fetch('post_ids'), kind: 'message')
                                          .where.not(user_id: current_user.id)
                                          .after_position(@participant.last_read_position)
                                          .pick(UNSEEN_IDS, UNSEEN_TIMES, UNSEEN_AUTHORS)
      { post_ids: Array(ids), first_event_at: Array(times).first, actor_ids: Array(authors).uniq }
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
