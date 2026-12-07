# frozen_string_literal: true

FactoryBot.define do
  factory :conversation_invitation do
    conversation
    organisation { conversation.organisation }
    invitation { association(:invitation, organisation: organisation, conversation_only: true) }
    added_by { conversation.creator }
  end
end
