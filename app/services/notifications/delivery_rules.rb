# frozen_string_literal: true

# What EmailDeliveryJob keeps of a mail it sent, by the type of the
# notification: the one seam of the job for a type that needs another rule.
#
# The default is the job's behaviour before the seam: the log row keeps the
# body (HTML, text, a preview) and the subject the mail went out with.
#
# A mail about new messages in a conversation (Conversations::MailJob) carries
# the full text of the messages, and its subject is the conversation's title.
# Both are correspondence between the people in it, and the mail log is read in
# the instance's admin area and kept for a year: its row keeps no body and the
# neutral subject the log row was created with (EmailLog.create_for_notification!,
# from the type alone). The admin sees that a mail went, to whom and when, not what it
# said.
#
# Whether the recipient may still get the mail is not a rule here: the job asks
# Notification.accessible_for, which for a conversation is the read rule
# (Conversation.visible_to).
#
# Entry point: for
module Notifications
  class DeliveryRules
    Rule = Data.define(:keeps_content) do
      def keeps_content?
        keeps_content
      end
    end

    DEFAULT = Rule.new(keeps_content: true)

    BY_EVENT_TYPE = {
      Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED => Rule.new(keeps_content: false)
    }.freeze

    def self.for(notification)
      BY_EVENT_TYPE.fetch(notification.event_type.to_s, DEFAULT)
    end
  end
end
