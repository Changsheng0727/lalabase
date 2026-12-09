# frozen_string_literal: true

# Tells the other participants of a conversation about one post, through ONE
# in-app row per recipient and conversation. No activity, no outbox event, no
# fanout: like IndexOutcomeNotifier, it writes its rows itself.
#
# Who is told is the read rule of the conversation from the other end
# (Conversation#visible_participants), without the author and without whoever
# muted the conversation (Conversation#muted_user_ids: no row, not even a fold
# into an unread one). Per recipient:
#
# * an unread row takes the post (RowEvents.fold!): one more in the count, the
#   post as its last one. Its first post stays the first one the reader has
#   not seen; post_ids records exactly which posts notified this recipient;
# * a read row comes back with this post alone (RowEvents.reopen!);
# * an archived row comes back as the reader's read mark leaves it
#   (Conversations::RowBackFromArchive, as when it is taken out of the archive
#   by hand), and takes the post as above: what they had not read before the
#   archive stays in the count;
# * without a row, or when the row is gone, a new row is written.
#
# The row names no project (a conversation's project is a label, never a
# right) and holds no text: the payload is post ids and the ids of the actors.
# One fingerprint per conversation, recipient and channel, so the unique index
# on the fingerprint holds one row per recipient; the partial unique index
# index_notifications_one_unread_conversation_row states the rule in the
# schema. A duplicate raises: it means a bug, not a race.
#
# Runs inside the transaction of the post, under the lock of the conversation
# row, which the caller takes first (Actors::PostToConversation): the
# conversation, then the participant rows, then the notification rows. It sends
# and enqueues nothing itself. It hands back an Outcome: the rows that are new
# to their reader (created or reopened), which the caller broadcasts after the
# commit (a fold sends nothing more to the web: the row was unread before, and
# its own commit refreshes the unread signals), the unread rows the post folded
# into, which the caller hands to the push with the new ones
# (Notifications::PushAnnounce: a second message into an unread conversation
# is pushed too), and the recipients whose mail clock it started, whose
# jobs the caller enqueues after the commit
# (Conversations::MailJob.schedule_first_looks).
#
# The clock of the one open mail starts for every recipient whose clock does
# not run (Conversation#start_mail_clocks!); a later post does not move a
# running one. A recipient who can get no mail about this conversation (the
# answer "never", a stop of the mail machinery: Conversations::MailGate#wanting)
# gets no clock and no job; whoever muted it is no recipient at all.
#
# Two steps in the order of the locks: the clocks are participant rows, the
# inbox rows notification rows. A caller that writes participant rows of its
# own after the post hands that write in as a block, which runs between the two
# steps (Actors::PostToConversation: the author's read takes the author's
# participant row and then their notification row).
#
# Entry point: call
module Notifications
  class ConversationNotifier
    include Notifications::Constants

    # rows: the in-app rows to broadcast; folded: the unread rows that took
    # the post, for the push only; mail_clocks: the users whose clock started,
    # each owed one job.
    Outcome = Data.define(:rows, :folded, :mail_clocks)

    def self.call(post:, &)
      new(post: post).call(&)
    end

    def initialize(post:)
      @post = post
      @conversation = post.conversation
    end

    def call
      mail_clocks = start_mail_clocks
      yield if block_given?
      write_rows(mail_clocks)
    end

    private

    # The first step, on participant rows: the users whose clock started now.
    def start_mail_clocks
      return [] if recipients.empty?

      wanting = Conversations::MailGate.wanting(conversation: @conversation, users: recipients)
      started = @conversation.start_mail_clocks!(wanting.map(&:id), at: event_time)
      wanting.select { |user| started.include?(user.id) }
    end

    # The second step, on notification rows, handed the clocks the first one
    # started.
    def write_rows(mail_clocks)
      return Outcome.new(rows: [], folded: [], mail_clocks: mail_clocks) if recipients.empty?

      # One query for every recipient's row, locked in id order like the other
      # writers of several rows, then one row at a time.
      rows = Notification.where(notifiable: @conversation, channel: CHANNEL_IN_APP,
                                recipient_id: recipients.map(&:id))
                         .order(:id).lock.index_by(&:recipient_id)
      @folded = []
      Outcome.new(rows: recipients.filter_map { |recipient| fold_or_open_row(recipient, rows[recipient.id]) },
                  folded: @folded, mail_clocks: mail_clocks)
    end

    # Read once for both steps: whom the post tells.
    def recipients
      @recipients ||= @conversation.visible_participants
                                   .where.not(id: [@post.user_id, *@conversation.muted_user_ids]).to_a
    end

    # The row to broadcast, or nil for a fold (kept in @folded for the push).
    # fold! and reopen! each decide on the row as the database holds it under
    # the row's lock: a row the reader
    # read or marked unread since it was loaded takes the other way, and a row
    # that is gone gets a new one. An archived row comes back first as the
    # reader's read mark leaves it (Conversations::RowBackFromArchive): unread
    # with what they had not read before the archive, which the post folds
    # into, or read, which the post reopens. New to its reader either way.
    def fold_or_open_row(recipient, row)
      return create_row(recipient) unless row

      back = row.state_archived? && Conversations::RowBackFromArchive.call(
        row: row, conversation: @conversation, user: recipient, read_position: read_positions.fetch(recipient.id, 0)
      )
      if RowEvents.fold!(notification: row, at: leading_time(row), actor_id: @post.user_id,
                         payload: { 'last_post_id' => @post.id, 'post_ids' => [@post.id] })
        return row if back

        @folded << row
        return nil
      end
      return row if RowEvents.reopen!(notification: row, at: event_time, actor_id: @post.user_id,
                                      payload: first_payload)

      create_row(recipient)
    end

    # The read marks of the participants, read once, for the rows that come
    # back from an archive.
    def read_positions
      @read_positions ||= @conversation.conversation_participants.pluck(:user_id, :last_read_position).to_h
    end

    def create_row(recipient)
      Notification.create!(
        organisation: @conversation.organisation,
        recipient: recipient,
        actor_id: @post.user_id,
        notifiable: @conversation,
        project: nil,
        event_type: EVENT_TYPE_CONVERSATION_POSTED,
        channel: CHANNEL_IN_APP,
        priority: PRIORITY_NORMAL,
        score: ScoreCalculator::DEFAULT_EVENT_SCORE,
        group_key: "conversation:#{@conversation.id}",
        group_count: 1,
        first_event_at: event_time,
        happened_at: event_time,
        last_event_at: RowEvents.arrival(at: event_time),
        payload: first_payload,
        dedupe_fingerprint: dedupe_fingerprint(recipient)
      )
    end

    # A row that starts with this post: it is the first and the last one.
    def first_payload
      { 'first_post_id' => @post.id, 'last_post_id' => @post.id, 'post_ids' => [@post.id],
        'actor_ids' => [@post.user_id] }
    end

    def event_time
      @post.created_at
    end

    # The time a fold hands in: the post's own, and never before the time the
    # row already shows. The post that is written is the newest of its
    # conversation (its position says so, under the conversation lock), so it
    # leads the row: its author is the row's actor and it is the row's last
    # post. fold! lets an event lead only when it is not earlier than the one
    # before, and the clock of a second server may stand behind. Without this
    # the row would keep naming the older post as its last one, and a read up
    # to that one would read the row with the newer post never shown.
    def leading_time(row)
      [event_time, row.happened_at].compact.max
    end

    # No post id: every post of the conversation lands on the same row.
    def dedupe_fingerprint(recipient)
      Digest::SHA256.hexdigest(
        "#{EVENT_TYPE_CONVERSATION_POSTED}:#{@conversation.id}:#{recipient.id}:#{CHANNEL_IN_APP}"
      )
    end
  end
end
