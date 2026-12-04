# frozen_string_literal: true

require 'rails_helper'

# Two acceptances of one invitation at the same moment, on two real connections with
# committed data: a double click on the acceptance page, or the acceptance page and the
# sign-up form sent together. The actor takes the lock on the invitation row first and
# reads its state under it, so the second run waits for the first and is then refused
# as "already accepted". Without the lock both pass the check on the copy they loaded;
# only the unique index stops the second one, as an exception.
#
# The first run is held inside its transaction until the example releases it; the
# second is watched in pg_stat_activity, never timed with a sleep.
RSpec.describe Actors::AcceptInvitation, 'two acceptances at once', :ci_guard do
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
    Current.reset
  end

  let(:organisation) { create(:organisation) }
  let(:inviter) { create(:user) }
  let(:invited_email) { 'otto.neu@example.com' }
  let(:invitation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, sent_at: 1.hour.ago)
    end
  end

  # One acceptance on a connection of its own. The tenant is set here as the acceptance
  # page sets it, so the example is about the lock and nothing else.
  def accept_in_thread(name, account_id: nil)
    Thread.new do
      Thread.current[:acceptance] = name
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          result = described_class.new(
            invitation: Invitation.find(invitation.id),
            current_user: account_id && User.find(account_id),
            password: 'securePassword1!', password_confirmation: 'securePassword1!'
          ).call
          [result.success?, result.errors]
        end
      end
    end
  end

  # Holds the run named `name` right before it writes the membership, inside its
  # transaction, until `release` is fed.
  def hold_before_the_membership(name, ready, release)
    allow(Membership).to receive(:create!).and_wrap_original do |original, *arguments, **options, &block|
      if Thread.current[:acceptance] == name
        ready << true
        release.pop
      end
      original.call(*arguments, **options, &block)
    end
  end

  def waiting_query(timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      query = ActiveRecord::Base.connection.select_value(<<~SQL.squish)
        SELECT query FROM pg_stat_activity
        WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
        LIMIT 1
      SQL
      return query if query
      return nil if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.02
    end
  end

  def cancel_lock_waits
    ActiveRecord::Base.connection.select_values(<<~SQL.squish)
      SELECT pg_cancel_backend(pid) FROM pg_stat_activity
      WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
    SQL
  end

  def race(account_id: nil)
    invitation
    ready = Queue.new
    release = Queue.new
    hold_before_the_membership(:first, ready, release)

    first = accept_in_thread(:first, account_id: account_id)
    Timeout.timeout(10) { ready.pop }
    second = accept_in_thread(:second, account_id: account_id)

    expect(waiting_query).to match(/FROM "invitations"/).and match(/FOR UPDATE/)

    release << true
    [first, second].each { |thread| raise 'a run did not end' unless thread.join(20) }
    [first.value, second.value]
  ensure
    cancel_lock_waits
    release&.<< true
    [first, second].compact.each { |thread| thread.join(5) || thread.kill }
  end

  it 'creates one account and one membership, and refuses the second run cleanly' do
    first, second = race

    expect(first).to eq([true, []])
    expect(second).to eq([false, ['invitation_already_accepted']])
    expect(User.where(email: invited_email).count).to eq(1)
    expect(Membership.where(organisation_id: organisation.id, user_id: User.find_by!(email: invited_email).id).count)
      .to eq(1)
    expect(UserActivity.where(action: 'invitation_accepted').count).to eq(1)
  end

  it 'gives an existing account one membership when it accepts twice at once' do
    account = create(:user, email: invited_email)

    first, second = race(account_id: account.id)

    expect(first).to eq([true, []])
    expect(second).to eq([false, ['invitation_already_accepted']])
    expect(Membership.where(organisation_id: organisation.id, user_id: account.id).count).to eq(1)
    expect(UserActivity.where(user_id: account.id, action: 'invitation_accepted').count).to eq(1)
  end
end
