# frozen_string_literal: true

# A push subscription of a token, on an invented relay host. The device part of
# the address is a run of hex digits made from a sequence, so no two rows share
# an address and none looks like a real device.
FactoryBot.define do
  factory :push_subscription do
    personal_access_token { association :personal_access_token, :app_session }
    user { personal_access_token.user }
    sequence(:endpoint) { |n| "https://push.example.com/push/v1/apns/sandbox/#{format('%064x', n)}" }
  end
end
