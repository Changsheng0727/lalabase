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
  #   (ConversationMailClocks.lost). The job decides as always: a reader who
  #   read meanwhile gets no mail, one who did not gets it, an hour late at
  #   worst.
  # * the hand-over: the job commits the email row, the participant's mark and
  #   the closed clock together, and hands the row to EmailDeliveryJob after the
  #   commit. A row still queued HAND_OVER_LOST_AFTER later, without a mail log
  #   (EmailDeliveryJob writes one before it sends), never reached that job: it
  #   is handed over again while EmailDeliveryJob.deliverable? says the job
  #   would send it, so a row the job leaves queued on purpose (the reader left
  #   the conversation, a gate is shut) is not handed over at every sweep. A row
  #   older than HAND_OVER_GIVEN_UP_AFTER is not: a day late, the mail tells of
  #   messages the person met in Lalabase long since.
  #
  # Every run takes at most BATCH of each, the oldest first; the next run takes
  # the rest. A job enqueued twice (a queue that runs later than the margin)
  # does no harm: MailJob runs under the lock of the conversation and stops
  # once the clock is closed, and EmailDeliveryJob skips a row that was sent.
  # An enqueue that fails here is reported and left for the next run.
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
      ConversationMailClocks.lost(before: Time.current - MailJob::CLOCK_LOST_AFTER, limit: BATCH).each do |participant|
        conversation = participant.conversation
        next unless conversation && participant.user

        ActsAsTenant.with_tenant(conversation.organisation) do
          MailJob.schedule(conversation, participant.user, wait: 0)
        end
      end
    end

    def hand_lost_rows_over_again
      lost_rows.each { |row| hand_over_again(row) }
    end

    # Queued email rows of the mail about new messages that no EmailDeliveryJob
    # has picked up: it writes the mail log before it sends.
    def lost_rows
      now = Time.current
      ActsAsTenant.without_tenant do
        Notification.where(event_type: EVENT_TYPE_CONVERSATION_POSTED, channel: CHANNEL_EMAIL, state: :queued,
                           created_at: (now - HAND_OVER_GIVEN_UP_AFTER)..(now - HAND_OVER_LOST_AFTER))
                    .where.not(id: EmailLog.where.not(notification_id: nil).select(:notification_id))
                    .includes(:organisation, :recipient, :notifiable)
                    .order(:created_at, :id).limit(BATCH).to_a
      end
    end

    def hand_over_again(row)
      return unless EmailDeliveryJob.deliverable?(row)

      ActsAsTenant.with_tenant(row.organisation) { EmailDeliveryJob.perform_later(row.id) }
    rescue *MailJob::UNREACHABLE, ActiveJob::EnqueueError => e
      Rails.error.report(e, handled: true, severity: :warning, source: 'conversations.mail_sweep_job',
                            context: { notification_id: row.id })
    end
  end
end
