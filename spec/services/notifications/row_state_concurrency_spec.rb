# frozen_string_literal: true

require 'rails_helper'

# What:  the three single actions of the token inbox (read, unread, archive) on
#        ONE row, in two connections at the same time. Notifications::RowState
#        takes the row lock and decides on the row as it is under the lock.
# Why:   each request looked the row up before it wrote. Without the lock, an
#        unread request that loaded the row as read wrote "queued" over an
#        archive that committed meanwhile: the archived row came back into the
#        inbox. And two copies of one request both wrote.
RSpec.describe Notifications::RowState, 'concurrent actions on one row', :ci_guard, :real_transactions, type: :service do
  before do
    make_token_owner_a_member(user, organisation)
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

  let(:reach) { PersonalAccessToken::Reach.new(project_ids_by_organisation: { organisation.id => nil }) }

  def change(notification, to)
    described_class.change(id: notification.id, user: user, reach: reach, to: to)
  end

  def in_thread(pid: nil)
    Thread.new do
      Thread.current.report_on_exception = false # The example receives the worker's exception through Thread#value.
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

  def state_of(notification)
    ActsAsTenant.without_tenant { Notification.where(id: notification.id).pick(:state) }
  end

  # The first transaction holds the notification lock until the second connection waits for it.
  def race(notification, second:, &first)
    held = Queue.new
    release = Queue.new
    pid = Queue.new
    holder = in_thread do
      Notification.transaction do
        first.call
        held << true
        release.pop
      end
    end
    Timeout.timeout(10) { held.pop }
    waiter = in_thread(pid: pid) { change(notification, second) }
    wait_for_lock(Timeout.timeout(10) { pid.pop })
    release << true
    Timeout.timeout(10) { [holder.value, waiter.value] }
  ensure
    release&.push(true)
    [holder, waiter].compact.each { |thread| thread.kill.join if thread.alive? }
  end

  it 'keeps a row archived when mark_as_unread waited for an archive' do
    notification = row(state: 'read')

    race(notification, second: :unread) { change(notification, :archive) }

    expect(state_of(notification)).to eq('archived')
  end

  it 'keeps a row archived when mark_as_read waited for an archive' do
    notification = row(state: 'queued')

    race(notification, second: :read) { change(notification, :archive) }

    expect(state_of(notification)).to eq('archived')
  end

  it 'archives a row when the archive waited for mark_as_unread' do
    notification = row(state: 'read')

    race(notification, second: :archive) { change(notification, :unread) }

    expect(state_of(notification)).to eq('archived')
  end

  it 'writes the row once when the same unread request runs twice at the same time' do
    notification = row(state: 'read')
    updates = Queue.new
    capture = lambda do |*, payload|
      updates << payload[:sql] if payload[:sql].match?(/\AUPDATE "notifications"/)
    end

    ActiveSupport::Notifications.subscribed(capture, 'sql.active_record') do
      race(notification, second: :unread) { change(notification, :unread) }
    end
    expect(state_of(notification)).to eq('queued')
    expect(updates.size).to eq(1)
  end

  it 'rechecks the project when the row lock waits for a ticket move' do
    project, destination = ActsAsTenant.with_tenant(organisation) { create_list(:project, 2, organisation: organisation) }
    make_token_owner_a_member(user, organisation, projects: [project])
    notification = row(state: 'read')
    ActsAsTenant.with_tenant(organisation) { notification.update!(project: project) }

    expect do
      race(notification, second: :unread) do
        ActsAsTenant.with_tenant(organisation) { notification.update!(project: destination) }
      end
    end.to raise_error(ActiveRecord::RecordNotFound)
    expect(state_of(notification)).to eq('read')
  end

  it 'marks a read row unread when nothing else runs (the counterpart of the races above)' do
    notification = row(state: 'read')

    change(notification, :unread)

    expect(state_of(notification)).to eq('queued')
  end

  it 'refuses an action it does not know' do
    notification = row(state: 'read')

    expect { change(notification, :restore) }.to raise_error(ArgumentError)
    expect(state_of(notification)).to eq('read')
  end
end
