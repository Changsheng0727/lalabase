# frozen_string_literal: true

require 'rails_helper'

# What: PushSubscription, the push address of one access token.
# Why: the address names a device. It is stored encrypted (and swept by
#   rake encryption:reencrypt_tokens), found by its digest, shown only as its
#   host, and belongs to one token and one subscription. The row hangs on a
#   person and a token, not on an organisation, so it is read without a tenant.
RSpec.describe PushSubscription do
  let(:user) { create(:user, email: 'person@example.com') }
  let(:token) { create(:personal_access_token, :app_session, user: user) }
  let(:address) { "https://push.example.com/push/v1/apns/sandbox/#{format('%064x', 1)}" }

  it 'stores the address encrypted, finds it by its digest and shows its host only' do
    subscription = described_class.create!(user: user, personal_access_token: token, endpoint: address)

    stored = described_class.connection.select_value(
      described_class.where(id: subscription.id).select(:endpoint).to_sql
    )
    expect(stored).not_to include(format('%064x', 1))
    expect(ActiveRecord::Encryption.encryptor.encrypted?(stored)).to be(true)
    expect(subscription.reload.endpoint).to eq(address)
    expect(subscription.endpoint_digest).to eq(Digest::SHA256.hexdigest(address))
    expect(described_class.find_by(endpoint_digest: described_class.digest(address))).to eq(subscription)
    expect(subscription.endpoint_host).to eq('push.example.com')
  end

  it 'is registered for the key rotation sweep with both encrypted columns' do
    expect(TokenReencryptable.registry.fetch('PushSubscription')).to eq(%i[endpoint auth_secret])
  end

  it 'allows one subscription per token, and another token gets its own' do
    described_class.create!(user: user, personal_access_token: token, endpoint: address)

    second = described_class.new(user: user, personal_access_token: token,
                                 endpoint: address.sub(/\h{64}\z/, format('%064x', 2)))
    expect(second).not_to be_valid
    expect { second.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)

    other_token = create(:personal_access_token, :app_session, user: user)
    expect(described_class.new(user: user, personal_access_token: other_token,
                               endpoint: address.sub(/\h{64}\z/, format('%064x', 2)))).to be_valid
  end

  it 'gives an address to one subscription only, and another address is free' do
    described_class.create!(user: user, personal_access_token: token, endpoint: address)
    other_token = create(:personal_access_token, :app_session, user: user)

    same_address = described_class.new(user: user, personal_access_token: other_token, endpoint: address)
    expect(same_address).not_to be_valid
    expect { same_address.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)

    same_address.endpoint = address.sub(/\h{64}\z/, format('%064x', 3))
    expect(same_address).to be_valid
  end

  it "refuses a token of another person, and takes the person's own" do
    stranger = create(:user, email: 'someone.else@example.com')
    expect(described_class.new(user: stranger, personal_access_token: token, endpoint: address)).not_to be_valid

    expect(described_class.new(user: user, personal_access_token: token, endpoint: address)).to be_valid
  end

  it 'goes with its token' do
    create(:push_subscription, personal_access_token: token)
    kept = create(:push_subscription)

    token.destroy!

    expect(described_class.all).to eq([kept])
  end

  it 'is tenant-free: read without a tenant and from inside any organisation' do
    subscription = create(:push_subscription, personal_access_token: token)
    organisation = create(:organisation)

    ActsAsTenant.without_tenant { expect(described_class.find_by(id: subscription.id)).to eq(subscription) }
    ActsAsTenant.with_tenant(organisation) { expect(described_class.find_by(id: subscription.id)).to eq(subscription) }
    expect(described_class).not_to respond_to(:scoped_by_tenant?)
  end
end
