# frozen_string_literal: true

require 'rails_helper'

# What:  the three single actions of the token inbox (read, unread, archive) on
#        ONE row, in two connections at the same time. Notifications::RowState
#        takes the row lock and decides on the row as it is under the lock.
# Why:   each request looked the row up before it wrote. Without the lock, an
#        unread request that loaded the row as read wrote "queued" over an
#        archive that committed meanwhile: the archived row came back into the
#        inbox. And two copies of one request both wrote.
RSpec.describe Notifications::RowState, 'concurrent actions on one row', :ci_guard, type: :service do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }

  def row(state:)
    ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: user, organisation: organisation, state: state,
                            read_at: state == 'queued' ? nil : 1.hour.ago)
    end
  end

  # Lets the thread marked :hold_in_lock stop inside the row lock, before it writes,
  # until `release` is fed.
  def hold_inside_lock(held, release)
    allow(described_class).to receive(:apply).and_wrap_original do |original, *args|
      if Thread.current[:hold_in_lock]
        Thread.current[:hold_in_lock] = false
        held << true
        release.pop
      end
      original.call(*args)
    end
  end

  def in_thread(hold: false, pid: nil)
    Thread.new do
      Thread.current[:hold_in_lock] = hold
      Prosopite.pause
      ActiveRecord::Base.connection_pool.with_connection do
        pid << ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()') if pid
        yield
      end
    end
  end

  def wait_for_lock(pid)
    sql = ActiveRecord::Base.sanitize_sql_array(
      ["SELECT count(*) FROM pg_stat_activity WHERE pid = ? AND wait_event_type = 'Lock'", pid]
    )
    Timeout.timeout(10) { sleep 0.01 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
  end

  def loaded(notification)
    ActsAsTenant.without_tenant { Notification.find(notification.id) }
  end

  def state_of(notification)
    ActsAsTenant.without_tenant { Notification.where(id: notification.id).pick(:state) }
  end

  # The second request loaded the row before the first one wrote: it carries a stale copy.
  def race(first:, second:, notification:)
    held = Queue.new
    release = Queue.new
    pid = Queue.new
    hold_inside_lock(held, release)
    stale = loaded(notification)
    holder = in_thread(hold: true) { described_class.change(loaded(notification), to: first) }
    Timeout.timeout(10) { held.pop }
    waiter = in_thread(pid: pid) { described_class.change(stale, to: second) }
    wait_for_lock(Timeout.timeout(10) { pid.pop })
    release << true
    [holder, waiter].each { |thread| thread.join(10) || raise('a thread did not finish') }
  end

  it 'keeps a row archived when mark_as_unread waited for an archive' do
    notification = row(state: 'read')

    race(first: :archive, second: :unread, notification: notification)

    expect(state_of(notification)).to eq('archived')
  end

  it 'keeps a row archived when mark_as_read waited for an archive' do
    notification = row(state: 'queued')

    race(first: :archive, second: :read, notification: notification)

    expect(state_of(notification)).to eq('archived')
  end

  it 'archives a row when the archive waited for mark_as_unread' do
    notification = row(state: 'read')

    race(first: :unread, second: :archive, notification: notification)

    expect(state_of(notification)).to eq('archived')
  end

  it 'writes the row once when the same unread request runs twice at the same time' do
    notification = row(state: 'read')
    updates = Queue.new
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      updates << payload[:sql] if payload[:sql].match?(/\AUPDATE "notifications"/)
    end

    race(first: :unread, second: :unread, notification: notification)

    ActiveSupport::Notifications.unsubscribe(subscriber)
    expect(state_of(notification)).to eq('queued')
    expect(updates.size).to eq(1)
  end

  it 'marks a read row unread when nothing else runs (the counterpart of the races above)' do
    notification = row(state: 'read')

    described_class.change(loaded(notification), to: :unread)

    expect(state_of(notification)).to eq('queued')
  end

  it 'refuses an action it does not know' do
    notification = row(state: 'read')

    expect { described_class.change(loaded(notification), to: :restore) }.to raise_error(ArgumentError)
    expect(state_of(notification)).to eq('read')
  end
end
