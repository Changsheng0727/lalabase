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
# Entry point: lost
class ConversationMailClocks
  def self.lost(before:, limit:)
    ActsAsTenant.without_tenant do
      ConversationParticipant.where(mail_open_since: ...before)
                             .includes(:user, conversation: :organisation)
                             .order(:mail_open_since, :id).limit(limit).to_a
    end
  end
end
