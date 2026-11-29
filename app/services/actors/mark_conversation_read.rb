# frozen_string_literal: true

module Actors
  # Books that a person read a conversation up to one message (up_to, the id
  # of the newest message they were shown).
  #
  # Under the lock of the conversation row (taken first, as in every write of
  # a conversation): the person must read the conversation
  # (ConversationPolicy#read?), and up_to must be a message of THIS
  # conversation the person reads (ConversationPost.visible_to). Their
  # last_read_at moves forward to it, never back. Their inbox row is read only
  # as far as what was shown: when later messages of others stand on it, it
  # stays unread and counts those (RowEvents.read_up_to!). A row that is gone
  # leaves nothing to do.
  class MarkConversationRead < BaseActor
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

        shown_id, shown_at = readable_posts.where(id: @up_to.to_s).pick(:id, :created_at) || refuse!(:invalid_post)
        @participant = @conversation.conversation_participants.find_by!(user_id: current_user.id)
        move_last_read_at(shown_at)
        read_row(shown_id, shown_at)
      end
    end

    private

    def readable_posts
      ConversationPost.visible_to(current_user).where(conversation_id: @conversation.id)
    end

    def move_last_read_at(shown_at)
      return if @participant.last_read_at && @participant.last_read_at >= shown_at

      @participant.update!(last_read_at: shown_at)
    end

    # The person's own row, through the inbox rule. It stands for the messages
    # of others that actually notified this recipient. A timestamp span alone
    # also includes posts skipped while their membership was inactive. Read the
    # remaining metadata only after RowEvents locks and checks the current row.
    def read_row(shown_id, shown_at)
      row = Notification.readable(Notification.where(notifiable: @conversation, recipient_id: current_user.id,
                                                     channel: Notifications::Constants::CHANNEL_IN_APP),
                                  current_user, @conversation.organisation).first
      return unless row

      Notifications::RowEvents.read_up_to!(notification: row, seen_last_post_id: shown_id) do |locked_row|
        unseen_metadata(locked_row, shown_at)
      end
    end

    # Only ids, the first timestamp and authors cross the database boundary:
    # never post bodies or an ActiveRecord object for every unread message.
    def unseen_metadata(row, shown_at)
      ids, first_at, authors = readable_posts.where(id: row.payload.fetch('post_ids'), kind: 'message')
                                             .where.not(user_id: current_user.id)
                                             .where('conversation_posts.created_at > ?', shown_at)
                                             .pick(Arel.sql('ARRAY_AGG(conversation_posts.id ORDER BY conversation_posts.created_at, conversation_posts.id)'),
                                                   Arel.sql('MIN(conversation_posts.created_at)'),
                                                   Arel.sql('ARRAY_AGG(conversation_posts.user_id ORDER BY conversation_posts.created_at, conversation_posts.id)'))
      { post_ids: Array(ids), first_event_at: first_at, actor_ids: Array(authors).uniq }
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
