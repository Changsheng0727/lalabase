# frozen_string_literal: true

require 'rails_helper'

# What: an app seat is released while the account of its holder is erased.
# Why: both remove the row and both write a line in the trail. The erasure does
#   not wait for the lock on the billing account, so each read the seat before
#   the other one's delete was committed, and the trail said twice that one seat
#   was released. Whoever removes the row locks it first: the second one waits
#   and finds no seat. Real commits and two connections, so the wait is real: the
#   second is watched in pg_stat_activity (LockWaits), never timed with a sleep.
RSpec.describe Actors::ReleaseAppSeat, :app_seats, :ci_guard do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
  end

  after { Prosopite.resume }

  let(:account) { create(:account) }
  let(:organisation) { create(:organisation, account: account) }
  let(:owner) { owner_of(account) }
  let(:person) { paid_member(organisation) }

  before do
    book_seats(account, seats: 1)
    give_seat(account, person, by: owner)
  end

  def release(pid_to: nil)
    ActiveRecord::Base.connection_pool.with_connection do
      pid_to&.push(backend_pid)
      described_class.call(account: Account.find(account.id), person: User.find(person.id), current_user: User.find(owner.id))
    end
  end

  def erase(pid_to: nil)
    ActiveRecord::Base.connection_pool.with_connection do
      pid_to&.push(backend_pid)
      ActsAsTenant.with_tenant(organisation) { User.find(person.id).soft_delete_and_anonymize! }
    end
  end

  # Holds the thread marked `first` inside its transaction, after it removed the
  # seat and before it commits, until `resume` is fed; `removed` says it got there.
  def hold_the_first_after_its_delete(receiver, method_name, removed:, resume:)
    allow(receiver).to receive(method_name).and_wrap_original do |original, *arguments, **options|
      if Thread.current[:first]
        removed << true
        resume.pop
      end
      original.call(*arguments, **options)
    end
  end

  # Starts the second run once the first holds the deleted row, and lets the first
  # commit only after the second is seen waiting for that row's lock.
  def race(first_run, second_run, removed:, resume:)
    first = Thread.new do
      Thread.current[:first] = true
      first_run.call
    end
    Timeout.timeout(10) { removed.pop }
    second_pid = Queue.new
    second = Thread.new { second_run.call(second_pid) }

    expect(waiting_for_lock?(Timeout.timeout(10) { second_pid.pop })).to be(true)
    resume << true
    [first.join(15)&.value, second.join(15)&.value]
  ensure
    resume.push(true)
    [first, second].each { |thread| thread&.join(2) || thread&.kill }
  end

  def released_lines
    AppSeats::Event.where(account_id: account.id, action: AppSeats::Event::RELEASED)
  end

  it 'writes one line when the erasure starts while the release holds the seat' do
    removed = Queue.new
    resume = Queue.new
    hold_the_first_after_its_delete(AppSeats::Event, :record!, removed: removed, resume: resume)

    result, = race(-> { release }, ->(pid) { erase(pid_to: pid) }, removed: removed, resume: resume)

    expect(result).to be_success
    expect(AppSeat.where(user_id: person.id)).to be_empty
    expect(released_lines.pluck(:acted_by_id)).to eq([owner.id])
  end

  it 'finds no seat to release when the erasure took it first' do
    removed = Queue.new
    resume = Queue.new
    hold_the_first_after_its_delete(AppSeats::Event, :create!, removed: removed, resume: resume)

    _, result = race(-> { erase }, ->(pid) { release(pid_to: pid) }, removed: removed, resume: resume)

    expect(result).not_to be_success
    expect(result.code).to eq(:not_assigned)
    expect(released_lines.pluck(:acted_by_id)).to eq([person.id])
  end
end
