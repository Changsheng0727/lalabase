# frozen_string_literal: true

require 'rails_helper'
require 'fugit'

# What: Notifications::PushSubscriptionPurgeJob, the daily sweep of push
#   subscriptions.
# Why: a token ends without a callback (revoked by update_all, expired by time),
#   so its subscription would stay and name a device nobody signs in with. An
#   address that only fails for two weeks is gone too. A subscription that can
#   still receive stays.
RSpec.describe Notifications::PushSubscriptionPurgeJob do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, email: 'person@example.com') }

  def subscription_for(token, **attributes)
    create(:push_subscription, personal_access_token: token, **attributes)
  end

  def live_token
    create(:personal_access_token, :app_session, user: user)
  end

  describe 'dead tokens' do
    it 'removes the subscription of a revoked token, and keeps the one of a live token' do
      revoked = subscription_for(live_token)
      revoked.personal_access_token.revoke!
      kept = subscription_for(live_token)

      described_class.perform_now

      expect(PushSubscription.all).to eq([kept])
    end

    it 'removes the subscription of a token switched to read-only, and keeps the one of a token that writes' do
      switched = subscription_for(create(:personal_access_token, :all_organisations, user: user, read_only: false))
      switched.personal_access_token.update!(read_only: true)
      kept = subscription_for(create(:personal_access_token, :all_organisations, user: user, read_only: false))

      described_class.perform_now

      expect(PushSubscription.all).to eq([kept])
    end

    it 'removes the subscription of an expired token, and keeps the one of a live token' do
      expiring = subscription_for(live_token)
      expiring.personal_access_token.update_columns(expires_at: 1.minute.ago)
      kept = subscription_for(live_token)

      described_class.perform_now

      expect(PushSubscription.all).to eq([kept])
    end

    it 'removes the subscription of a token revoked to make room for a newer device, and keeps the newer ones' do
      tokens = Array.new(PersonalAccessToken::MAX_APP_SESSIONS) do |index|
        create(:personal_access_token, :app_session, user: user, created_at: (20 - index).minutes.ago)
      end
      subscriptions = tokens.map { |token| subscription_for(token) }

      made_room = PersonalAccessToken.make_room_for_app_session!(user)
      expect(made_room).to eq([tokens.first])

      described_class.perform_now

      expect(PushSubscription.where(id: subscriptions.map(&:id))).to match_array(subscriptions.drop(1))
    end
  end

  describe 'failing addresses' do
    it 'removes a subscription that has failed for more than 14 days, and keeps one failing for less' do
      gone = subscription_for(live_token, first_failed_at: 15.days.ago, failed_attempts: 30)
      kept = subscription_for(live_token, first_failed_at: 13.days.ago, failed_attempts: 20)

      described_class.perform_now

      expect(PushSubscription.find_by(id: gone.id)).to be_nil
      expect(PushSubscription.all).to eq([kept])
    end

    it 'removes one whose last delivery was before the failures began, and keeps one delivered to since' do
      gone = subscription_for(live_token, first_failed_at: 15.days.ago, last_delivered_at: 16.days.ago)
      kept = subscription_for(live_token, first_failed_at: 15.days.ago, last_delivered_at: 1.day.ago)
      never_failed = subscription_for(live_token, last_delivered_at: 30.days.ago)

      described_class.perform_now

      expect(PushSubscription.find_by(id: gone.id)).to be_nil
      expect(PushSubscription.where(id: [kept.id, never_failed.id]).count).to eq(2)
    end

    it 'counts the 14 days from now' do
      subscription = subscription_for(live_token, first_failed_at: Time.current)

      travel_to(13.days.from_now) { described_class.perform_now }
      expect(PushSubscription.find_by(id: subscription.id)).to be_present

      # The token stays live, so only the failures remove the row.
      travel_to(15.days.from_now) do
        expect(subscription.personal_access_token.reload).to be_active
        described_class.perform_now
      end
      expect(PushSubscription.find_by(id: subscription.id)).to be_nil
    end
  end

  it 'logs counts only, never an address' do
    dead = subscription_for(live_token)
    dead.personal_access_token.revoke!
    lines = []
    allow(Rails.logger).to receive(:info).and_wrap_original do |original, *args, &block|
      lines << args.first.to_s
      original.call(*args, &block)
    end

    described_class.perform_now

    logged = lines.grep(/PushSubscriptionPurge/).join
    expect(logged).to include('removed 1')
    expect(logged).not_to include(dead.endpoint)
    expect(logged).not_to include('push.example.com')
  end

  it 'runs daily in production and staging' do
    schedule = YAML.load_file(Rails.root.join('config/recurring.yml'))

    %w[production staging].each do |env|
      entry = schedule.fetch(env).fetch('push_subscription_purge')
      expect(entry['class']).to eq(described_class.name)
      expect(Fugit.parse(entry['schedule'])).to be_present
    end
  end
end
