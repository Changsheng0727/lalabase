# frozen_string_literal: true

require 'rails_helper'

# What: a deactivation of the member that starts while "Um Übergabe bitten" is being
#   written waits until the request has committed.
# Why: the actor locks the member's row FOR SHARE and asks the policy again under that
#   lock, so a request is written only for a member who reads at that moment, and
#   nobody deactivates the member between the question and the commit. Without the
#   lock the deactivation slips past while the row is still being written. Real
#   commits and two connections, so the deactivation really waits.
RSpec.describe Actors::RequestConversationHandover, :ci_guard do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  let(:organisation) { create(:organisation) }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def person(role)
    user = create(:user)
    in_org { create(:membership, user: user, organisation: organisation, role: role, active: true) }
    user
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # How long the request holds its transaction open after the question was asked.
  def hold = 0.6

  it 'keeps a deactivation of the member waiting until the request has committed' do
    ada = person(in_org { create(:admin_role, organisation: organisation) })
    ben = person(in_org { create(:role, organisation: organisation) })
    membership_id = in_org { Membership.find_by!(user_id: ben.id).id }

    # The request has asked the policy under its lock and holds its transaction open
    # while the deactivation starts.
    asked = Queue.new
    allow_any_instance_of(described_class).to receive(:write_row).and_wrap_original do |original, *args|
      asked << true
      sleep hold
      original.call(*args)
    end

    request = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        membership = in_org { Membership.find(membership_id) }
        described_class.call(membership: membership, current_user: User.find(ada.id))
      end
    end
    deactivation = Thread.new do
      asked.pop
      started = now
      ActiveRecord::Base.connection_pool.with_connection do
        in_org { Membership.where(id: membership_id).update_all(active: false) }
      end
      now - started
    end
    result, waited = [request, deactivation].map { |thread| thread.join(15)&.value }

    expect(result).to be_success
    expect(waited).to be > hold / 2
    in_org do
      expect(Membership.find(membership_id)).not_to be_active
      expect(Notification.where(recipient_id: ben.id, notifiable_type: 'Organisation').count).to eq(1)
    end
  ensure
    [request, deactivation].each { |thread| thread&.kill if thread&.alive? }
  end
end
