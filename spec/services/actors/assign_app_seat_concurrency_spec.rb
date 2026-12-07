# frozen_string_literal: true

require 'rails_helper'

# What: two people hand out the last app seat of an account at the same moment.
# Why: each counts the seats that are taken and then writes its own. Without the lock
#   on the row of the account both count none, both write, and the account holds two
#   seats where one was booked: the number would hold only for people who click
#   slowly. Real commits and two connections, so the second one really waits.
RSpec.describe Actors::AssignAppSeat, :app_seats, :ci_guard do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
  end

  after { Prosopite.resume }

  def assign(account_id, person_id, by_id)
    ActiveRecord::Base.connection_pool.with_connection do
      described_class.call(account: Account.find(account_id), person: User.find(person_id), current_user: User.find(by_id))
    end
  end

  it 'writes exactly one seat when two assignments race for the last one' do
    account = create(:account)
    organisation = create(:organisation, account: account)
    owner = owner_of(account)
    admin = account_admin(organisation)
    first_person = paid_member(organisation)
    second_person = paid_member(organisation)
    book_seats(account, seats: 1)

    # The first assignment has read the contract under the lock and holds its
    # transaction open while the second starts: with the lock the second waits
    # here, without it it counts no seat and writes its own.
    first_holds_the_lock = Queue.new
    allow(AppSeats::Contract).to receive(:standing_for).and_wrap_original do |original, *arguments, **options|
      contract = original.call(*arguments, **options)
      if Thread.current[:first_assignment]
        first_holds_the_lock << true
        sleep 0.4
      end
      contract
    end

    first = Thread.new do
      Thread.current[:first_assignment] = true
      assign(account.id, first_person.id, owner.id)
    end
    second = Thread.new do
      first_holds_the_lock.pop
      assign(account.id, second_person.id, admin.id)
    end
    results = [first, second].map { |thread| thread.join(15)&.value }

    expect(results.map(&:success?)).to eq([true, false])
    expect(results.last.code).to eq(:no_seat_left)
    expect(AppSeat.where(account: account).pluck(:user_id)).to eq([first_person.id])
    expect(AppSeats::Event.where(account_id: account.id).count).to eq(1)
  ensure
    [first, second].each { |thread| thread&.kill if thread&.alive? }
  end
end
