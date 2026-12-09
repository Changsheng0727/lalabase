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
  # somebody else must still read it or be invited into it with an invitation
  # that can still be accepted (Conversation#somebody_else_for?, which the state
  # a token reads asks too). The text comes as plain text and is
  # stored as escaped HTML (Posts::PlainTextBody). The post takes the next
  # position of the conversation (Conversation.take_post_position!, the order
  # of its posts), and the conversation's last_post_at moves to the post.
  # Writing reads nothing by itself: a reply may
  # come from a page that did not show the latest messages, or from a door that
  # shows none (a token, the assistant). The caller names the newest message it
  # showed (seen_up_to:, a post id); the author has read up to that one
  # (Actors::MarkConversationRead, in this transaction). The notifier writes the
  # rows of the others in the same transaction and starts their mail clocks;
  # the rows that are new to their reader are broadcast after the commit, and so
  # is the live signal of the conversation (a stamp, never the post:
  # Conversations::LiveSignal), and the clocks that started get their jobs
  # (Conversations::MailJob.schedule_first_looks). The push hears of the new
  # rows and of the unread rows the post folded into
  # (Notifications::PushAnnounce), so every message is pushed while the web is
  # told only of rows new to their reader. All of these are hints about a
  # message that is written: none raises in production (each reports a failure
  # of its own, a bug included), so nothing after the commit turns the answer
  # into "not sent", and one does not keep another from being sent. Outside
  # production a bug in any of them but the push raises, so a spec shows it;
  # the push raises nowhere (it also runs inside the fanout's transaction).
  #
  # A message takes the conversation out of the archive of every participant
  # who did not mute it, the author's included, before the notifier
  # brings their archived row back (as their read mark leaves it, with the
  # message on it); a muted participant keeps it archived and
  # gets no row (Conversation#muted_by?).
  class PostToConversation < BaseActor
    def initialize(conversation:, params:, current_user:, origin: 'web', seen_up_to: nil)
      super()
      @conversation = conversation
      @seen_up_to = seen_up_to
      @params = params.to_h.with_indifferent_access
      @current_user = current_user
      @origin = origin
      @outcome = nil
    end

    def record
      @post
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).create_post?
        refuse!(:frozen) if @conversation.frozen_at
        refuse!(:alone) unless @conversation.somebody_else_for?(current_user)

        @post = write_post
        @conversation.advance_last_post_at!(@post)
        bring_back_from_archives
        # The author's read between the mail clocks (participant rows) and the
        # inbox rows of the others: the order of the locks.
        @outcome = Notifications::ConversationNotifier.call(post: @post) { read_up_to_seen }
      end
    end

    private

    # After the commit, under the tenant of the conversation
    # (Notifications::AnnounceRows: the badge count is read inside it, and the
    # commit may come after the caller's tenant ended). The mail jobs come last:
    # outside production a bug there raises, and it must not keep the signal
    # from the open pages.
    def enqueue_jobs
      rows = @outcome.rows
      organisation = @conversation.organisation
      enqueue_after_commit { Notifications::AnnounceRows.call(rows: rows, organisation: organisation) }
      announce_to_push
      signal_open_pages
      schedule_mail_clocks
    end

    # After the commit: the rows new to their reader and the unread rows the
    # post folded into, each to the push subscriptions of its reader.
    def announce_to_push
      rows = @outcome.rows + @outcome.folded
      enqueue_after_commit { Notifications::PushAnnounce.call(rows: rows) }
    end

    # The first look of every mail clock the post started, FIRST_WAIT later.
    def schedule_mail_clocks
      conversation = @conversation
      users = @outcome.mail_clocks
      enqueue_after_commit { Conversations::MailJob.schedule_first_looks(conversation: conversation, users: users) }
    end

    # After the commit: the pages that show this conversation learn that
    # something was posted, by a stamp and nothing else
    # (Conversations::LiveSignal). Each asks for the post through the read rule.
    # The signal is handed the conversation's organisation and asks its switch;
    # this writer asks none.
    def signal_open_pages
      conversation_id = @conversation.id
      position = @post.position
      organisation = @conversation.organisation
      enqueue_after_commit do
        Conversations::LiveSignal.call(conversation_id: conversation_id, position: position, organisation: organisation)
      end
    end

    def write_post
      body = @params[:body]
      refuse!(:invalid_body) if body.is_a?(String) && !body.valid_encoding?
      html = body.is_a?(String) ? Posts::PlainTextBody.call(body: body) : ''
      refuse!(:blank_body) if html.blank?

      @conversation.conversation_posts.create!(
        organisation: @conversation.organisation, user: current_user,
        kind: 'message', origin: @origin, content: html
      )
    end

    # One statement over the participant rows, after the conversation lock and
    # before the author's read takes a notification row (the order of the locks).
    def bring_back_from_archives
      @conversation.conversation_participants.where.not(archived_at: nil)
                   .where.not(user_id: @conversation.muted_user_ids)
                   .update_all(archived_at: nil, updated_at: Time.current)
    end

    def read_up_to_seen
      return if @seen_up_to.blank?

      result = MarkConversationRead.call(conversation: @conversation, current_user: current_user, up_to: @seen_up_to)
      raise ActorError.new(result.errors, code: result.code) unless result.success?
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
