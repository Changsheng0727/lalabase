# frozen_string_literal: true

# What EmailDeliveryJob asks of a mail by the type of its notification: the one
# seam of the job for a type that needs another rule. Two questions:
# * whether the mail may still go (#deliverable?), beside the access rule the
#   job asks for every type;
# * what the log row keeps of a mail it sent (#keeps_content?).
#
# The default is the job's behaviour before the seam: every mail the access
# rule lets through goes, and the log row keeps the body (HTML, text, a
# preview) and the subject the mail went out with.
#
# A mail about new messages in a conversation (Conversations::MailJob) carries
# the full text of the messages, and its subject is the conversation's title.
# Both are correspondence between the people in it, and the mail log is read in
# the instance's admin area and kept for a year: its row keeps no body and the
# neutral subject the log row was created with (EmailLog.create_for_notification!,
# from the type alone). The admin sees that a mail went, to whom and when, not what it
# said.
#
# The same mail goes only while the gates Conversations::MailJob asked are open
# (Conversations::MailGate: the switch of the organisation, the person's answer
# and its stop, the mute), and while one of the messages it carries is still
# unread (Conversation#unread_among?, the read mark the job wrote it by): the job
# asks both before every attempt, so a retry, a row handed over again by
# Conversations::MailSweepJob and the admin's resend of a failed or bounced mail
# send nothing once the person said "never", the provider stopped the address,
# conversations were switched off, or the person read the messages meanwhile.
# Whether the recipient still reads the conversation is not a rule here: the job
# asks Notification.accessible_for, which for a conversation is the read rule
# (Conversation.visible_to).
#
# Entry point: for
module Notifications
  class DeliveryRules
    # gate: nil (no gate of its own) or a callable taking the notification.
    Rule = Data.define(:keeps_content, :gate) do
      def keeps_content?
        keeps_content
      end

      def deliverable?(notification)
        gate.nil? || gate.call(notification)
      end
    end

    DEFAULT = Rule.new(keeps_content: true, gate: nil)

    CONVERSATION_MAIL_GATE = lambda do |notification|
      conversation = notification.notifiable
      recipient = notification.recipient
      Conversations::MailGate.open?(conversation: conversation, user: recipient) &&
        conversation.unread_among?(recipient, Array(notification.payload['post_ids']))
    end

    BY_EVENT_TYPE = {
      Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED =>
        Rule.new(keeps_content: false, gate: CONVERSATION_MAIL_GATE)
    }.freeze

    def self.for(notification)
      BY_EVENT_TYPE.fetch(notification.event_type.to_s, DEFAULT)
    end
  end
end
