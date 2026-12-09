# frozen_string_literal: true

FactoryBot.define do
  factory :conversation_successor_proposal do
    conversation
    organisation { conversation.organisation }
    # Active members of the conversation's organisation whose role takes a seat.
    candidate { association(:user, strategy: :create, organisation: organisation) }
    proposed_by { association(:user, strategy: :create, organisation: organisation) }
  end
end
