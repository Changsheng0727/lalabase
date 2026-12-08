# frozen_string_literal: true

module Conversations
  # Picks up what the mail about new messages lost on its way, every
  # INTERVAL (config/recurring.yml). Two steps of Conversations::MailJob end
  # after a commit, and an enqueue there can fail without anybody trying again:
  #
  # * the clock: a post starts it, and its job is enqueued after the commit
  #   (MailJob.schedule_first_looks), and a job that comes back enqueues the
  #   next one after its own commit (MailJob#come_back). A job that could not
  #   be enqueued, gave up after its retries or failed leaves its clock open,
  #   and an open clock keeps every later post from starting one. A clock older
  #   than MailJob::CLOCK_LOST_AFTER gets a job again, due now
  #   (ConversationMailClocks.lost); one of an erased account, whose job cannot
  #   load it, is closed (ConversationMailClocks.close_without_account!). The
  #   job decides as always: a reader who read meanwhile gets no mail, one who
  #   did not gets it, an hour late at worst.
  # * the hand-over: the job commits the email row, the participant's mark and
  #   the closed clock together, and hands the row to EmailDeliveryJob after the
  #   commit. A row still queued HAND_OVER_LOST_AFTER later, without a mail log
  #   (EmailDeliveryJob writes one before it sends), never reached that job: it
  #   is handed over again while EmailDeliveryJob.deliverable? says the job
  #   would send it, so a row the job leaves queued on purpose (the reader left
  #   the conversation, a gate is shut) is not handed over at every sweep, and,
  #   as for a lost clock, a reader who read its messages meanwhile gets no
  #   mail (Notifications::DeliveryRules). A row older than
  #   HAND_OVER_GIVEN_UP_AFTER is not: a day late, the mail tells of messages
  #   the person met in Lalabase long since.
  #
  # Every run gives at most BATCH clocks a job and hands at most BATCH rows over,
  # the oldest first; the next run takes the rest. The rows are read a page at a
  # time until BATCH went or none is left: a row the job leaves queued on purpose
  # stays in the window for a day, and a run that read only the oldest BATCH and
  # then asked them would find nothing behind as many of them. A job enqueued
  # twice (a queue that runs later than the margin) does no harm: MailJob runs
  # under the lock of the conversation and stops once the clock is closed, and
  # EmailDeliveryJob skips a row that was sent, also when two of its runs meet
  # (EmailDeliveryJob#claim_delivery).
  # An enqueue that fails here is reported and left for the next run, and so is
  # a row whose question raised (#hand_over_again).
  class MailSweepJob < ApplicationJob
    include Notifications::Constants

    queue_as :default

    INTERVAL = 10.minutes
    HAND_OVER_LOST_AFTER = 30.minutes
    HAND_OVER_GIVEN_UP_AFTER = 1.day
    BATCH = 500

    def perform
      give_lost_clocks_a_job
      hand_lost_rows_over_again
    end

    private

    def give_lost_clocks_a_job
      before = Time.current - MailJob::CLOCK_LOST_AFTER
      ConversationMailClocks.close_without_account!(before: before)
      ConversationMailClocks.lost(before: before, limit: BATCH).each do |participant|
        conversation = participant.conversation
        next unless conversation && participant.user

        ActsAsTenant.with_tenant(conversation.organisation) do
          MailJob.schedule(conversation, participant.user, wait: 0)
        end
      end
    end

    def hand_lost_rows_over_again
      now = Time.current
      handed = 0
      each_lost_row(now) do |row|
        handed += 1 if hand_over_again(row)
        break if handed >= BATCH
      end
    end

    # Queued email rows of the mail about new messages that no EmailDeliveryJob
    # has picked up (it writes the mail log before it sends), the oldest first,
    # a page of BATCH at a time.
    def each_lost_row(now, &)
      after = nil
      loop do
        page = lost_rows(now, after: after)
        page.each(&)
        break if page.size < BATCH

        after = page.last
      end
    end

    def lost_rows(now, after:)
      ActsAsTenant.without_tenant do
        rows = Notification.where(event_type: EVENT_TYPE_CONVERSATION_POSTED, channel: CHANNEL_EMAIL, state: :queued,
                                  created_at: (now - HAND_OVER_GIVEN_UP_AFTER)..(now - HAND_OVER_LOST_AFTER))
                           .where.not(id: EmailLog.where.not(notification_id: nil).select(:notification_id))
        rows = rows.where('(notifications.created_at, notifications.id) > (?, ?)', after.created_at, after.id) if after
        rows.includes(:organisation, :recipient, :notifiable).order(:created_at, :id).limit(BATCH).to_a
      end
    end

    # Whether the row was handed over. A failure is reported and the run goes on
    # with the next row, as MailJob's own enqueues do (MailJob.schedule): a row
    # that raises stays in the window for a day, the oldest first, and raised it
    # would end every run before the rows behind it. Anything but a lost database
    # or queue is a bug, raised outside production.
    def hand_over_again(row)
      return false unless EmailDeliveryJob.deliverable?(row)

      ActsAsTenant.with_tenant(row.organisation) { EmailDeliveryJob.perform_later(row.id) }
      true
    rescue *MailJob::UNREACHABLE, ActiveJob::EnqueueError => e
      report(e, row)
    rescue StandardError => e
      raise if Rails.application.config.x.actors.reraise_unexpected

      report(e, row)
    end

    def report(error, row)
      Rails.error.report(error, handled: true, severity: :warning, source: 'conversations.mail_sweep_job',
                                context: { notification_id: row.id })
      false
    end
  end
end
