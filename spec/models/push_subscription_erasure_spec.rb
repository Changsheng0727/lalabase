# frozen_string_literal: true

require 'rails_helper'

# What: both account-erasure paths remove the push addresses of the account.
# Why: a push address names a device. The soft delete fires no dependent:, so the
# erasure removes the rows itself (PersonalDataErasure#erase_push_subscriptions!),
# on the path a person takes (User::DeletionLifecycle) and on the path an operator
# takes (Admin::User). spec/models/user_erasure_path_parity_spec.rb guards the
# steps that existed before; this file adds the push step on both paths.
RSpec.describe 'Push subscriptions on account erasure', type: :model do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:colleague) { create(:user, organisation: organisation) }

  before do
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: user, organisation: organisation,
                        role: create(:role, organisation: organisation), active: true)
  end

  after { ActsAsTenant.current_tenant = nil }

  shared_examples 'removes the push addresses of the account' do
    it "removes the account's subscriptions and leaves a colleague's" do
      own = create(:push_subscription, personal_access_token: create(:personal_access_token, :app_session, user: user))
      colleagues = create(:push_subscription,
                          personal_access_token: create(:personal_access_token, :app_session, user: colleague))

      record.soft_delete_and_anonymize!

      expect(PushSubscription.find_by(id: own.id)).to be_nil
      expect(PushSubscription.find_by(id: colleagues.id)).to be_present
    end
  end

  context 'when the person erases their own account (User::DeletionLifecycle)' do
    let(:record) { user }

    include_examples 'removes the push addresses of the account'
  end

  context 'when an operator erases the account (Admin::User)' do
    let(:record) { ActsAsTenant.without_tenant { Admin::User.find(user.id) } }

    include_examples 'removes the push addresses of the account'
  end
end
