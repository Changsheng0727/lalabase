# frozen_string_literal: true

# The clocks of the mail about new messages (conversation_participants.
# mail_open_since) that have lost their job, for Conversations::MailSweepJob:
# a clock that started before `before` and is still open. A running clock
# always has a job due before then (Conversations::MailJob::CLOCK_LOST_AFTER
# says why), so such a clock is one whose job could not be enqueued, gave up
# after its retries, or failed.
#
# A read of the system, across the organisations, and nobody's: it hands back
# participant rows with their conversation (and its organisation) and their
# user, and the sweep gives each one a job, which asks the read rule and the
# gates before anything goes (Conversations::MailJob). It lives beside the
# models because the conversation guard keeps every other read of the three
# models outside app/models to Conversation.visible_to, which answers for one
# person (spec/architecture/conversation_visibility_guard_spec.rb).
#
# A clock of an erased account is no lost clock: an erased account is no user
# (User is soft-deleted), its job cannot load it and is discarded, and nothing
# would ever close the clock. Kept open, such clocks stood first in every run
# and hid the lost clocks behind them, so the sweep closes them first
# (close_without_account!) and `lost` names accounts that exist.
#
# Entry points: lost, close_without_account!
class ConversationMailClocks
  def self.lost(before:, limit:)
    ActsAsTenant.without_tenant do
      open_before(before).where(user_id: User.select(:id))
                         .includes(:user, conversation: :organisation)
                         .order(:mail_open_since, :id).limit(limit).to_a
    end
  end

  # Closes the clocks of erased accounts that started before `before`, without
  # a mail, each in the lock order of every write of a conversation: the
  # conversation row, then the participant row.
  def self.close_without_account!(before:)
    ActsAsTenant.without_tenant do
      open_before(before).where.not(user_id: User.select(:id)).includes(:conversation).find_each do |participant|
        ConversationParticipant.transaction do
          participant.conversation.lock!('FOR NO KEY UPDATE')
          participant.lock!('FOR NO KEY UPDATE')
          participant.update_columns(mail_open_since: nil, updated_at: Time.current) if participant.mail_open_since
        end
      end
    end
  end

  def self.open_before(before)
    ConversationParticipant.where(mail_open_since: ...before)
  end
  private_class_method :open_before
end
