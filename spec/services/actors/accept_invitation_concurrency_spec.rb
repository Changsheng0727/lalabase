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
  def accept_in_thread(name, account_id: nil, invitation_id: invitation.id)
    Thread.new do
      Thread.current[:acceptance] = name
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation) do
          result = described_class.new(
            first_name: 'Otto', last_name: 'Neuling',
            invitation: Invitation.find(invitation_id),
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

  def lock_on_the_invitation
    /FROM "invitations".*FOR UPDATE/m
  end

  # The statement of the run that waits for the lock on the invitation, looked for by
  # its text: another backend of this database may wait for a lock in the same moment,
  # and that is no word about the acceptance. With no such statement in time, the first
  # statement that waits instead (or nil), so the example names what it found.
  def waiting_query(pattern: lock_on_the_invitation, timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      # The observer may itself hold the membership transaction. Refresh PostgreSQL's
      # statistics snapshot so it sees the other connection reach the lock.
      ActiveRecord::Base.connection.execute('SELECT pg_stat_clear_snapshot()')
      queries = ActiveRecord::Base.connection.select_values(<<~SQL.squish)
        SELECT query FROM pg_stat_activity
        WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
      SQL
      found = queries.find { |query| query.match?(pattern) }
      return found if found
      return queries.first if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.02
    end
  end

  def cancel_lock_waits
    ActiveRecord::Base.connection.select_values(<<~SQL.squish)
      SELECT pg_cancel_backend(pid) FROM pg_stat_activity
      WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
    SQL
  end

  # Called in ensure: a run that still waits is cancelled, so a broken lock fails its
  # example instead of hanging the file. Joining a run that was cancelled here raises its
  # error; that error is dropped, or it would replace the failure that led here.
  def end_the_runs(release, *threads)
    cancel_lock_waits
    release&.<< true
    threads.compact.each do |thread|
      thread.join(5) || thread.kill
    rescue StandardError
      nil
    end
  end

  def race(account_id: nil, first_id: invitation.id, second_id: invitation.id, lock: lock_on_the_invitation)
    ready = Queue.new
    release = Queue.new
    hold_before_the_membership(:first, ready, release)

    first = accept_in_thread(:first, account_id: account_id, invitation_id: first_id)
    Timeout.timeout(10) { ready.pop }
    second = accept_in_thread(:second, account_id: account_id, invitation_id: second_id)

    expect(waiting_query(pattern: lock)).to match(lock)

    release << true
    [first, second].each { |thread| raise 'a run did not end' unless thread.join(20) }
    [first.value, second.value]
  ensure
    end_the_runs(release, first, second)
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

  it 'accepts two distinct conversation invitations with one membership' do
    account = create(:user, email: invited_email, terms_accepted_at: 1.day.ago)
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, organisation: organisation, user: inviter)
      invitations = Array.new(2) do
        target = create(:conversation, organisation: organisation, creator: inviter)
        pending = create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, conversation_only: true)
        create(:conversation_invitation, conversation: target, invitation: pending)
        pending
      end

      outcomes = race(account_id: account.id, first_id: invitations.first.id, second_id: invitations.last.id,
                      lock: /pg_advisory_xact_lock\(/)
      expect(outcomes).to eq([[true, []], [true, []]])
      expect(Membership.where(organisation_id: organisation.id, user_id: account.id).count).to eq(1)
      expect(Conversation.visible_to(account).count).to eq(2)
    end
  end

  it 'waits for a membership deactivation and refuses the join when it commits' do
    account = create(:user, email: invited_email, terms_accepted_at: 1.day.ago)
    acceptance = nil
    ActsAsTenant.with_tenant(organisation) do
      membership = create(:membership, organisation: organisation, user: account)
      target = create(:conversation, organisation: organisation, creator: inviter)
      pending = create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, conversation_only: true)
      create(:conversation_invitation, conversation: target, invitation: pending)

      membership.with_lock do
        membership.update!(active: false)
        acceptance = accept_in_thread(:second, account_id: account.id, invitation_id: pending.id)
        lock = /FROM "memberships".*FOR UPDATE/m
        expect(waiting_query(pattern: lock)).to match(lock)
      end

      expect(acceptance.join(20)&.value).to eq([false, [I18n.t('flash.accept_invitations.membership_inactive')]])
      expect(pending.reload).not_to be_accepted
      expect(target.conversation_participants.exists?(user_id: account.id)).to be(false)
    end
  ensure
    end_the_runs(nil, acceptance)
  end

  # An admin changes the role of the invitation in the list while the invitee accepts
  # it. The change takes the lock the acceptance takes (Invitation#change_while_pending),
  # so one of them waits: the membership carries the old role or the new one, never
  # anything else, and a change that comes after the acceptance writes nothing.
  describe 'with a change of the invitation at the same moment' do
    let(:old_role) { ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Mitarbeit') } }
    let(:new_role) { ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Projektleitung') } }
    let(:invitation) do
      ActsAsTenant.with_tenant(organisation) do
        create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, sent_at: 1.hour.ago,
                            role: old_role, locale: 'de')
      end
    end

    def change_in_thread
      Thread.new do
        Thread.current[:acceptance] = :change
        ActiveRecord::Base.connection_pool.with_connection do
          ActsAsTenant.with_tenant(organisation) do
            Invitation.find(invitation.id).change_while_pending(role: Role.find(new_role.id), locale: 'en')
          end
        end
      end
    end

    # Holds the change inside its transaction, after its lock and right before it writes.
    def hold_the_change_before_it_writes(ready, release)
      allow_any_instance_of(Invitation).to receive(:update).and_wrap_original do |original, *arguments|
        if Thread.current[:acceptance] == :change
          ready << true
          release.pop
        end
        original.call(*arguments)
      end
    end

    def membership_role
      Membership.find_by!(organisation_id: organisation.id, user_id: User.find_by!(email: invited_email).id).role_id
    end

    def stored_invitation
      Invitation.unscoped.where(id: invitation.id).pick(:role_id, :locale)
    end

    def run_both(first_name)
      [invitation, new_role]
      ready = Queue.new
      release = Queue.new
      if first_name == :change
        hold_the_change_before_it_writes(ready, release)
      else
        hold_before_the_membership(:first, ready, release)
      end

      first = first_name == :change ? change_in_thread : accept_in_thread(:first)
      Timeout.timeout(10) { ready.pop }
      second = first_name == :change ? accept_in_thread(:second) : change_in_thread

      expect(waiting_query).to match(lock_on_the_invitation)

      release << true
      [first, second].each { |thread| raise 'a run did not end' unless thread.join(20) }
      [first.value, second.value]
    ensure
      end_the_runs(release, first, second)
    end

    it 'gives the new role when the change comes first: the acceptance waits and reads what it wrote' do
      changed, accepted = run_both(:change)

      expect(changed).to be(true)
      expect(accepted).to eq([true, []])
      expect(membership_role).to eq(new_role.id)
      expect(stored_invitation).to eq([new_role.id, 'en'])
      expect(User.find_by!(email: invited_email).memberships.count).to eq(1)
    end

    it 'gives the old role when the acceptance comes first: the change waits, then writes nothing' do
      accepted, changed = run_both(:acceptance)

      expect(accepted).to eq([true, []])
      expect(changed).to be(false)
      expect(membership_role).to eq(old_role.id)
      expect(stored_invitation).to eq([old_role.id, 'de'])
      expect(User.find_by!(email: invited_email).memberships.count).to eq(1)
    end
  end
end
