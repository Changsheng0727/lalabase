# frozen_string_literal: true

module Actors
  # Writes one message into a conversation and tells the other participants.
  #
  # Order of the locks, the same in every write of a conversation: the
  # conversation row (FOR NO KEY UPDATE) first, then participant rows, then
  # notification rows. One lock per conversation puts a post and a read one
  # after the other.
  #
  # Under the lock: the person must read the conversation
  # (ConversationPolicy#create_post?), the conversation must not be frozen, and
  # somebody else must still read it. The text comes as plain text and is
  # stored as escaped HTML (Posts::PlainTextBody). The conversation's
  # last_post_at and the author's own last_read_at move to the post. The
  # notifier writes the rows in the same transaction; the rows that are new to
  # their reader are broadcast after the commit.
  class PostToConversation < BaseActor
    def initialize(conversation:, params:, current_user:, origin: 'web')
      super()
      @conversation = conversation
      @params = params.to_h.with_indifferent_access
      @current_user = current_user
      @origin = origin
      @rows = []
    end

    def record
      @post
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).create_post?
        refuse!(:frozen) if @conversation.frozen_at
        refuse!(:alone) unless @conversation.visible_participants.where.not(id: current_user.id).exists?

        @post = write_post
        @conversation.update!(last_post_at: @post.created_at)
        mark_own_post_read
        @rows = Notifications::ConversationNotifier.call(post: @post)
      end
    end

    private

    # After the commit, under the tenant of the conversation: the badge count is
    # read inside it, and the commit may come after the caller's tenant ended.
    def enqueue_jobs
      rows = @rows
      organisation = @conversation.organisation
      enqueue_after_commit do
        ActsAsTenant.with_tenant(organisation) do
          rows.each { |row| Notifications::BroadcastService.new(row).broadcast_creation }
        end
      end
    end

    def write_post
      body = @params[:body]
      html = body.is_a?(String) ? Posts::PlainTextBody.call(body: body) : ''
      refuse!(:blank_body) if html.blank?

      @conversation.conversation_posts.create!(
        organisation: @conversation.organisation, user: current_user,
        kind: 'message', origin: @origin, content: html
      )
    end

    # Whoever writes has read the conversation up to their own post.
    def mark_own_post_read
      participant = @conversation.conversation_participants.find_by!(user_id: current_user.id)
      return if participant.last_read_at && participant.last_read_at >= @post.created_at

      participant.update!(last_read_at: @post.created_at)
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
