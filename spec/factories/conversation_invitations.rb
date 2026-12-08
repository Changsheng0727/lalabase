# frozen_string_literal: true

FactoryBot.define do
  factory :conversation_invitation do
    conversation
    organisation { conversation.organisation }
    invitation { association(:invitation, organisation: organisation, conversation_only: true) }
    added_by { conversation.creator }
    # Sent for the conversation when the invitation was sent, as every write that sends
    # one sets both to one moment.
    sent_at { invitation&.sent_at || Time.current }
  end
end
