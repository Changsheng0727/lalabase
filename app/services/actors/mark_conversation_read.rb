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

        shown = readable_posts.find_by(id: @up_to.to_s) || refuse!(:invalid_post)
        @participant = @conversation.conversation_participants.find_by!(user_id: current_user.id)
        move_last_read_at(shown)
        read_row(shown)
      end
    end

    private

    def readable_posts
      ConversationPost.visible_to(current_user).where(conversation_id: @conversation.id)
    end

    def move_last_read_at(shown)
      return if @participant.last_read_at && @participant.last_read_at >= shown.created_at

      @participant.update!(last_read_at: shown.created_at)
    end

    # The person's own row, through the inbox rule. It stands for the messages
    # of others (no system entry and nothing of their own) between its first and
    # its last event; those of them after the shown one were not shown. Counted
    # inside the row's own span, so a stale up_to counts nothing the row was read
    # past before, and nothing the row never stood for.
    def read_row(shown)
      row = Notification.readable(Notification.where(notifiable: @conversation, recipient_id: current_user.id,
                                                     channel: Notifications::Constants::CHANNEL_IN_APP),
                                  current_user, @conversation.organisation).first
      return unless row

      unseen = readable_posts.where(kind: 'message').where.not(user_id: current_user.id)
                             .where('conversation_posts.created_at > ?', shown.created_at)
                             .where(created_at: row.first_event_at..(row.happened_at || row.last_event_at))
                             .order(:created_at, :id).to_a
      Notifications::RowEvents.read_up_to!(notification: row, seen_last_post_id: shown.id, unseen: unseen)
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
