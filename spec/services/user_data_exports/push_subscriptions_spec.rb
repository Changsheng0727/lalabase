# frozen_string_literal: true

require 'rails_helper'

# What: what the personal data export says about push subscriptions. The host of
#   each address and its dates, for the person's own subscriptions only.
# Why: the address names a device (it is the push service's handle for it) and
#   the keys are secrets. The person learns that a device gets push and through
#   which relay, without the export becoming a copy of the address.
RSpec.describe 'Push subscriptions in the personal data export' do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, email: 'person@example.com') }
  let(:other_user) { create(:user, email: 'someone.else@example.com') }

  def subscription(owner, **attributes)
    create(:push_subscription, personal_access_token: create(:personal_access_token, :app_session, user: owner),
                               **attributes)
  end

  it 'exports the host and the dates of the own subscriptions, and nobody else\'s' do
    own = freeze_time do
      subscription(user, auth_secret: 'invented-auth-secret', p256dh: 'invented-public-key',
                         last_delivered_at: 1.hour.ago, first_failed_at: nil)
    end
    subscription(other_user)

    rows = JSON.parse(UserDataExports::Builder.new(user).files['push_subscriptions.json'])

    expect(rows.size).to eq(1)
    expect(rows.first.keys).to match_array(%w[endpoint_host created_at last_delivered_at first_failed_at])
    expect(rows.first['endpoint_host']).to eq('push.example.com')
    expect(Time.zone.parse(rows.first['created_at'])).to eq(own.created_at)
    expect(Time.zone.parse(rows.first['last_delivered_at'])).to eq(own.last_delivered_at)
    expect(rows.first['first_failed_at']).to be_nil
  end

  it 'leaves out the address and the keys' do
    own = subscription(user, auth_secret: 'invented-auth-secret', p256dh: 'invented-public-key')

    file = UserDataExports::Builder.new(user).files['push_subscriptions.json']

    expect(file).not_to include(own.endpoint, own.endpoint.split('/').last, 'invented-auth-secret',
                                'invented-public-key')
    expect(file).to include('push.example.com')
  end
end
