# frozen_string_literal: true

require 'rails_helper'

# What: Actors::SavePushSubscription, the write behind PUT /api/v1/push_subscription.
# Why: one subscription per token and one per address. A device that signs in
#   under another token takes its address along, so whoever used it before gets
#   nothing more on it. Nothing is written while push is off on the instance or
#   when the address is not one the instance allows.
RSpec.describe Actors::SavePushSubscription do
  let(:user) { create(:user, email: 'person@example.com') }
  let(:token) { create(:personal_access_token, :app_session, user: user) }

  before { allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['push.example.com']) }

  def address(number)
    "https://push.example.com/push/v1/apns/sandbox/#{format('%064x', number)}"
  end

  def call(endpoint, current_user: user, for_token: token)
    described_class.call(current_user: current_user, token: for_token, endpoint: endpoint)
  end

  it "saves the address for the caller's token" do
    result = call(address(1))

    expect(result).to be_success
    expect(result.resource).to have_attributes(user: user, personal_access_token: token, endpoint: address(1),
                                               endpoint_host: 'push.example.com')
    expect(PushSubscription.count).to eq(1)
  end

  it "replaces the token's earlier address" do
    first = call(address(1)).resource

    second = call(address(2)).resource

    expect(PushSubscription.find_by(id: first.id)).to be_nil
    expect(PushSubscription.all).to eq([second])
    expect(second.endpoint).to eq(address(2))
  end

  it 'changes nothing for the same address again' do
    first = call(address(1)).resource

    again = call(address(1))

    expect(again).to be_success
    expect(again.resource).to eq(first)
    expect(PushSubscription.all).to eq([first])
  end

  # The purge removes an address that only failed; a client that names it
  # again shows the device is there.
  it 'forgets the failures when the same token names the same address again, and keeps those of another address' do
    first = call(address(1)).resource
    first.update_columns(failed_attempts: 3, first_failed_at: 15.days.ago)
    other_user = create(:user)
    other = call(address(2), current_user: other_user,
                             for_token: create(:personal_access_token, :app_session, user: other_user)).resource
    other.update_columns(failed_attempts: 2, first_failed_at: 3.days.ago)

    expect(call(address(1)).resource).to eq(first)

    expect(first.reload).to have_attributes(failed_attempts: 0, first_failed_at: nil)
    expect(other.reload.failed_attempts).to eq(2)
  end

  it 'takes the address away from another token that named it, and leaves other addresses alone' do
    earlier_token = create(:personal_access_token, :app_session, user: user)
    taken = call(address(1), for_token: earlier_token).resource
    colleague = create(:push_subscription, endpoint: address(9))

    saved = call(address(1)).resource

    expect(PushSubscription.find_by(id: taken.id)).to be_nil
    expect(PushSubscription.where(id: [saved.id, colleague.id]).count).to eq(2)
    expect(saved.personal_access_token).to eq(token)
  end

  it 'takes the address from a token of another person too' do
    stranger = create(:user, email: 'someone.else@example.com')
    stranger_token = create(:personal_access_token, :app_session, user: stranger)
    call(address(1), current_user: stranger, for_token: stranger_token)

    call(address(1))

    expect(PushSubscription.pluck(:user_id)).to eq([user.id])
  end

  describe 'refusals' do
    it 'refuses while push is off on the instance, and saves once it is on again' do
      SystemSetting.set(:push_delivery_enabled, false)

      result = call(address(1))

      expect(result).not_to be_success
      expect(result.code).to eq(:push_disabled)
      expect(PushSubscription.count).to eq(0)

      SystemSetting.set(:push_delivery_enabled, true)
      expect(call(address(1))).to be_success
    end

    it 'refuses an address the instance does not allow without naming it, and keeps the earlier one' do
      kept = call(address(1)).resource

      result = call("https://push.other.example/push/#{format('%064x', 2)}")

      expect(result).not_to be_success
      expect(result.code).to eq(:invalid_endpoint)
      expect(result.errors.join).to eq(I18n.t('services.notifications.push_endpoint.host_not_allowed'))
      expect(result.errors.join).not_to include(format('%064x', 2))
      expect(PushSubscription.all).to eq([kept])

      expect(call(address(2))).to be_success
    end

    it 'raises for a token of another account, and takes the own one' do
      stranger = create(:user, email: 'someone.else@example.com')

      expect { call(address(1), current_user: stranger) }.to raise_error(ArgumentError)
      expect(PushSubscription.count).to eq(0)

      expect(call(address(1))).to be_success
    end
  end
end
