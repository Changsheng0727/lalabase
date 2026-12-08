# frozen_string_literal: true

require 'rails_helper'

# What:  the three single actions of the token inbox (read, unread, archive) on
#        ONE row, in two connections at the same time.
#        Actors::ChangeNotificationRowState takes the row lock and decides on
#        the row as it is under the lock.
#        With bundle: true the action locks every row about the subject
#        before it changes one (Notifications::SubjectBundle.lock).
# Why:   each request looked the row up before it wrote. Without the lock, an
#        unread request that loaded the row as read wrote "queued" over an
#        archive that committed meanwhile: the archived row came back into the
#        inbox. And two copies of one request both wrote, an archive too: its
#        second copy moved archived_at and fired the unread signals again.
#        A bundle that changed its members without holding them would let an
#        action on another member land in between, on a row it had not seen.
RSpec.describe Actors::ChangeNotificationRowState, 'concurrent actions on one row', :ci_guard, :real_transactions,
               type: :service do
  include ActiveSupport::Testing::TimeHelpers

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

  def change(notification, to, bundle: false)
    described_class.call(id: notification.id, reach: reach, change: to, current_user: user, bundle: bundle)
  end

  def archived_at_of(notification)
    ActsAsTenant.without_tenant { Notification.where(id: notification.id).pick(:archived_at) }
  end

  # The UPDATE statements on notifications the block sends, from every connection.
  def updates_during(&)
    updates = Queue.new
    capture = lambda do |*, payload|
      updates << payload[:sql] if payload[:sql].match?(/\AUPDATE "notifications"/)
    end
    ActiveSupport::Notifications.subscribed(capture, 'sql.active_record', &)
    updates.size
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
  def race(notification, second:, bundle: false, &first)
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
    waiter = in_thread(pid: pid) { change(notification, second, bundle: bundle) }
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

    updates = updates_during { race(notification, second: :unread) { change(notification, :unread) } }

    expect(state_of(notification)).to eq('queued')
    expect(updates).to eq(1)
  end

  it 'writes the row once when the same archive runs twice at the same time' do
    notification = row(state: 'read')

    updates = updates_during { race(notification, second: :archive) { change(notification, :archive) } }

    expect(state_of(notification)).to eq('archived')
    expect(updates).to eq(1)
  end

  it 'leaves an archived row and its archived_at as they are when it is archived again' do
    notification = row(state: 'read')
    change(notification, :archive)
    first = archived_at_of(notification)

    travel 1.minute do
      updates = updates_during { change(notification, :archive) }
      expect(updates).to eq(0)
    end

    expect(state_of(notification)).to eq('archived')
    expect(archived_at_of(notification)).to eq(first)
  end

  it 'rechecks the project when the row lock waits for a ticket move' do
    project, destination = ActsAsTenant.with_tenant(organisation) { create_list(:project, 2, organisation: organisation) }
    make_token_owner_a_member(user, organisation, projects: [project])
    notification = row(state: 'read')
    ActsAsTenant.with_tenant(organisation) { notification.update!(project: project) }

    _, result = race(notification, second: :unread) do
      ActsAsTenant.with_tenant(organisation) { notification.update!(project: destination) }
    end

    expect(result).not_to be_success
    expect(result.code).to eq(:not_found)
    expect(state_of(notification)).to eq('read')
  end

  it 'marks a read row unread when nothing else runs (the counterpart of the races above)' do
    notification = row(state: 'read')

    expect(change(notification, :unread)).to be_success

    expect(state_of(notification)).to eq('queued')
  end

  describe 'with bundle: true, on the rows about one subject' do
    let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
    let(:ticket) do
      ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, organisation: organisation, creator: user) }
    end

    def member(state:)
      ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: user, organisation: organisation, notifiable: ticket, project: project,
                              state: state, read_at: state == 'queued' ? nil : 1.hour.ago)
      end
    end

    before { make_token_owner_a_member(user, organisation, projects: [project]) }

    it 'holds every member: an unread on another member waits for the archive and leaves it archived' do
      named = member(state: 'queued')
      other = member(state: 'read')

      race(other, second: :unread) { change(named, :archive, bundle: true) }

      expect([state_of(named), state_of(other)]).to eq(%w[archived archived])
    end

    it 'waits for a member another action holds, and leaves that member as the action left it' do
      named = member(state: 'queued')
      other = member(state: 'queued')

      _, result = race(named, second: :read, bundle: true) { change(other, :archive) }

      expect(result).to be_success
      expect([state_of(named), state_of(other)]).to eq(%w[read archived])
    end

    it 'reads the bundle once when two reads name different members at the same time' do
      first = member(state: 'queued')
      second = member(state: 'queued')

      updates = updates_during { race(second, second: :read, bundle: true) { change(first, :read, bundle: true) } }

      expect([state_of(first), state_of(second)]).to eq(%w[read read])
      # The named row by itself, the other member in bulk; the second read finds nothing unread.
      expect(updates).to eq(2)
    end
  end

  it 'refuses an action it does not know' do
    notification = row(state: 'read')

    result = change(notification, :restore)

    expect(result.code).to eq(:invalid_input)
    expect(state_of(notification)).to eq('read')
  end
end
