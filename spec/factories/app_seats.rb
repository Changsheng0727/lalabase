# frozen_string_literal: true

FactoryBot.define do
  factory :app_seat_contract, class: 'AppSeats::Contract' do
    account
    seats { 3 }
    starts_at { 1.day.ago }
    granted_by_email { 'operator@example.com' }

    trait :upcoming do
      starts_at { 1.month.from_now }
    end

    trait :revoked do
      revoked_at { 1.hour.ago }
      revoked_by_email { 'operator@example.com' }
    end
  end

  factory :app_seat do
    account
    user
    assigned_by { association :user }
  end
end
