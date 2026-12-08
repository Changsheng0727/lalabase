# frozen_string_literal: true

require 'rails_helper'

# What: an app seat is released while the account of its holder is erased.
# Why: both remove the row and both write a line in the trail. The erasure does
#   not wait for the lock on the billing account, so each read the seat before
#   the other one's delete was committed, and the trail said twice that one seat
#   was released. Whoever removes the row locks it first: the second one waits
#   and finds no seat. Real commits and two connections, so the wait is real.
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

  def release
    ActiveRecord::Base.connection_pool.with_connection do
      described_class.call(account: Account.find(account.id), person: User.find(person.id), current_user: User.find(owner.id))
    end
  end

  def erase
    ActiveRecord::Base.connection_pool.with_connection do
      ActsAsTenant.with_tenant(organisation) { User.find(person.id).soft_delete_and_anonymize! }
    end
  end

  # Holds the thread marked `first` open inside its transaction, after it
  # removed the seat and before it commits, and tells the other one to start.
  def hold_the_first_after_its_delete(receiver, method_name)
    removed = Queue.new
    allow(receiver).to receive(method_name).and_wrap_original do |original, *arguments, **options|
      if Thread.current[:first]
        removed << true
        sleep 0.4
      end
      original.call(*arguments, **options)
    end
    removed
  end

  def released_lines
    AppSeats::Event.where(account_id: account.id, action: AppSeats::Event::RELEASED)
  end

  it 'writes one line when the erasure starts while the release holds the seat' do
    removed = hold_the_first_after_its_delete(AppSeats::Event, :record!)

    first = Thread.new do
      Thread.current[:first] = true
      release
    end
    second = Thread.new do
      removed.pop
      erase
    end
    result = first.join(15)&.value
    second.join(15)

    expect(result).to be_success
    expect(AppSeat.where(user_id: person.id)).to be_empty
    expect(released_lines.pluck(:acted_by_id)).to eq([owner.id])
  ensure
    [first, second].each { |thread| thread&.kill if thread&.alive? }
  end

  it 'finds no seat to release when the erasure took it first' do
    removed = hold_the_first_after_its_delete(AppSeats::Event, :create!)

    first = Thread.new do
      Thread.current[:first] = true
      erase
    end
    second = Thread.new do
      removed.pop
      release
    end
    first.join(15)
    result = second.join(15)&.value

    expect(result).not_to be_success
    expect(result.code).to eq(:not_assigned)
    expect(released_lines.pluck(:acted_by_id)).to eq([person.id])
  ensure
    [first, second].each { |thread| thread&.kill if thread&.alive? }
  end
end
