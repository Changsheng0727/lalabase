# frozen_string_literal: true

module Conversations
  # The one mail about a conversation that collects what one participant has not
  # read yet, at the right moment, or none.
  #
  # The clock: a post starts it for every participant it tells whose clock does
  # not run (Conversation#start_mail_clocks!, from
  # Notifications::ConversationNotifier), and this job is enqueued FIRST_WAIT
  # later, after the commit. A later post does not move the clock, so one open
  # mail collects every post until it goes.
  #
  # The job, under the lock of the conversation row (the order of every write of
  # a conversation: the conversation, then participant rows, then notification
  # rows), for one participant:
  # * no clock runs: stop (an earlier run decided already);
  # * conversations are switched off in the organisation, the person does not
  #   read the conversation any more (Conversation.visible_to), their setting
  #   says "never", or they muted the conversation: close without a mail;
  # * the in-app row is read, or no post of others is newer than the read mark
  #   and the last mail: close without a mail;
  # * the clock follows the oldest post the mail would carry when the person
  #   read the one that started it (forward only, so no wait is cut short), and
  #   both waits count from it;
  # * that post has not been unread for FIRST_WAIT yet: come back then, for
  #   every setting (the job of the first post can find only a post written a
  #   moment ago);
  # * the setting is not "always", the person is active in Lalabase
  #   (User#online?) and that post has not been unread for AWAY_WAIT yet: come
  #   back in FIRST_WAIT, at the latest when AWAY_WAIT is over;
  # * otherwise: write the email row with the ids of the posts it carries, move
  #   the participant's mailed_up_to_position to the newest of them, close the
  #   clock, and hand the row to EmailDeliveryJob after the commit.
  #
  # "Unread" and "already mailed" are positions (the order of a conversation's
  # posts), never times. A mail carries the posts that told this person (the
  # in-app row's post_ids: not those written while they could not read) and that
  # are behind both their read mark and the newest post an earlier mail carried.
  # The row is written with those ids, so what the mail says is fixed when it is
  # born; the mailer reads the posts through ConversationPost.visible_to again.
  #
  # FIRST_WAIT and AWAY_WAIT are not settings: the line under one's own new
  # message ("whoever has not read it by ... is notified by their settings",
  # ConversationsHelper) is true for everybody only while no setting can push a
  # mail beyond AWAY_WAIT.
  class MailJob < ApplicationJob
    include Notifications::Constants

    queue_as :default

    # Five minutes after the first unread post the mail goes, and while the
    # person is active in Lalabase, once a post stayed unread for an hour.
    FIRST_WAIT = 5.minutes
    AWAY_WAIT = 1.hour

    # A clock older than this has lost its job: the next post starts it again
    # (Conversation#start_mail_clocks!). Well past AWAY_WAIT and a few rounds of
    # FIRST_WAIT, so a running clock is never taken for a lost one.
    CLOCK_LOST_AFTER = 2.hours

    GROUP_KEY_PREFIX = 'conversation_mail'

    # A moment without the database or the queue: tried again. A job that gives
    # up leaves its clock, which the next post starts again after
    # CLOCK_LOST_AFTER.
    UNREACHABLE = Notifications::AnnounceRows::UNREACHABLE
    retry_on ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, *UNREACHABLE,
             wait: :polynomially_longer, attempts: 5

    # The conversation is gone, or the account (an erased account is no user):
    # there is nobody to write to and nothing to write about.
    discard_on ActiveJob::DeserializationError, ActiveRecord::RecordNotFound

    # The clocks a post just started (`users`, the accounts whose clock
    # Conversation#start_mail_clocks! started) get their jobs after the commit of
    # the post. Under the tenant of the conversation, which each job takes with
    # it. The accounts are handed in, loaded before the commit: after it nothing
    # is read. A job that cannot be enqueued is reported and never raised: the
    # post is written, and nothing after its commit may answer it as "not sent";
    # the clock it leaves is started again by a later post after
    # CLOCK_LOST_AFTER. Anything else is a bug: raised outside production,
    # reported in production (as Notifications::AnnounceRows does).
    def self.schedule_after_commit(conversation:, users:)
      return if users.empty?

      organisation = conversation.organisation
      ActiveRecord.after_all_transactions_commit do
        ActsAsTenant.with_tenant(organisation) do
          users.each { |user| schedule(conversation, user, wait: FIRST_WAIT) }
        end
      end
    end

    def self.schedule(conversation, user, wait:)
      set(wait: wait).perform_later(conversation, user)
    rescue *UNREACHABLE, ActiveJob::EnqueueError => e
      report(e, conversation, user)
    rescue StandardError => e
      raise if Rails.application.config.x.actors.reraise_unexpected

      report(e, conversation, user)
    end

    def self.report(error, conversation, user)
      Rails.error.report(error, handled: true, severity: :warning, source: 'conversations.mail_job',
                                context: { conversation_id: conversation.id, user_id: user.id })
    end

    def perform(conversation, user)
      @conversation = conversation
      @user = user
      ActsAsTenant.with_tenant(conversation.organisation) do
        Conversation.transaction do
          conversation.lock!('FOR NO KEY UPDATE')
          decide
        end
      end
    end

    private

    attr_reader :conversation, :user

    def decide
      participant = conversation.conversation_participants.lock('FOR NO KEY UPDATE').find_by(user_id: user.id)
      return if participant.nil? || participant.mail_open_since.nil?
      return close(participant) unless gates_open?

      posts = due_posts(participant)
      return close(participant) if posts.empty?

      follow_oldest_unread(participant, posts.first)
      later = next_look(participant)
      return come_back(later) if later

      send_mail(participant, posts)
    end

    # Whether a mail may go at all, whatever is unread.
    def gates_open?
      Conversations.enabled_in?(conversation.organisation) &&
        conversation.visible_to?(user) &&
        mail_setting != User::NotificationSettings::CONVERSATION_MAIL_NEVER &&
        !muted?
    end

    def mail_setting
      user.notification_settings.conversation_mail
    end

    # The person muted this conversation: no mail about it. Asked of the
    # subscription of the conversation in the mode every muted subject uses.
    def muted?
      NotificationSubscription.where(user_id: user.id, subscribable: conversation).mode_mute.exists?
    end

    # The posts this mail carries, in their order: messages of others that told
    # this person (the unread in-app row's post_ids), read through the rule, and
    # behind both the read mark and the last mail. None when the row is read.
    def due_posts(participant)
      row = unread_row
      return [] unless row

      ConversationPost.visible_to(user)
                      .where(conversation_id: conversation.id, kind: ConversationPost::MESSAGE,
                             id: Array(row.payload['post_ids']))
                      .where.not(user_id: user.id)
                      .after_position([participant.last_read_position, participant.mailed_up_to_position].max)
                      .in_order.to_a
    end

    def unread_row
      Notification.readable(Notification.where(notifiable: conversation, recipient_id: user.id, channel: CHANNEL_IN_APP),
                            user, conversation.organisation).unread.first
    end

    # Both waits count from the oldest post this mail would carry. The clock
    # started with the first post that told the person, and when they read that
    # one in the meantime, a later post is the one that has stayed unread: the
    # clock moves forward to it, never back.
    def follow_oldest_unread(participant, oldest)
      return unless oldest.created_at > participant.mail_open_since

      participant.update_columns(mail_open_since: oldest.created_at, updated_at: Time.current)
    end

    # When to look again, or nil when the mail goes now. Five minutes after
    # the post that stayed unread, whatever the setting; then, while the person
    # is in Lalabase and the hour is not over, every FIRST_WAIT until it is.
    def next_look(participant)
      since = participant.mail_open_since
      return since + FIRST_WAIT if Time.current < since + FIRST_WAIT
      return unless waits_for_reader?(participant)

      [Time.current + FIRST_WAIT, since + AWAY_WAIT].min
    end

    # The person is in Lalabase and the hour is not over: they may still read it
    # there. "always" does not wait.
    def waits_for_reader?(participant)
      mail_setting != User::NotificationSettings::CONVERSATION_MAIL_ALWAYS && user.online? &&
        Time.current < participant.mail_open_since + AWAY_WAIT
    end

    def come_back(at)
      conversation_ref = conversation
      user_ref = user
      ActiveRecord.after_all_transactions_commit do
        self.class.schedule(conversation_ref, user_ref, wait: [at - Time.current, 0].max)
      end
    end

    def close(participant)
      participant.update_columns(mail_open_since: nil, updated_at: Time.current)
    end

    def send_mail(participant, posts)
      row = write_email_row(posts)
      participant.update_columns(mailed_up_to_position: posts.last.position, mail_open_since: nil,
                                 updated_at: Time.current)
      row_id = row.id
      ActiveRecord.after_all_transactions_commit { hand_over(row_id) }
    end

    # The row is born with what it says: the ids of the posts and of their
    # authors, and no text (the mailer reads the posts when it writes the mail).
    def write_email_row(posts)
      first = posts.first
      last = posts.last
      Notification.create!(
        organisation: conversation.organisation, recipient: user, actor_id: last.user_id,
        notifiable: conversation, project: nil,
        event_type: EVENT_TYPE_CONVERSATION_POSTED, channel: CHANNEL_EMAIL, state: :queued,
        priority: PRIORITY_NORMAL, score: Notifications::ScoreCalculator::DEFAULT_EVENT_SCORE,
        group_key: "#{GROUP_KEY_PREFIX}:#{conversation.id}", group_count: posts.size,
        first_event_at: first.created_at, happened_at: last.created_at,
        last_event_at: Notifications::RowEvents.arrival(at: last.created_at),
        payload: { 'post_ids' => posts.map(&:id), 'actor_ids' => posts.map(&:user_id).uniq,
                   'first_post_id' => first.id, 'last_post_id' => last.id },
        dedupe_fingerprint: fingerprint(last)
      )
    end

    # One mail per recipient and newest post: a second mail always carries a
    # newer post, and the same mail cannot be written twice.
    def fingerprint(last)
      Digest::SHA256.hexdigest(
        "#{EVENT_TYPE_CONVERSATION_POSTED}:#{conversation.id}:#{user.id}:#{CHANNEL_EMAIL}:#{last.position}"
      )
    end

    # After the commit, reported and never raised like the clock's own jobs: the
    # row stays queued and the admin's mail log shows nothing went.
    def hand_over(row_id)
      EmailDeliveryJob.perform_later(row_id)
    rescue *UNREACHABLE, ActiveJob::EnqueueError => e
      self.class.report(e, conversation, user)
    end
  end
end
