# frozen_string_literal: true

require 'rails_helper'

# What: taking the app seat of one person back (Actors::ReleaseAppSeat).
# Why: releasing is the only way a seat becomes free again, and the way back below
#   the booked number after it was lowered. A seat that cannot be released is paid
#   for and used by nobody.
RSpec.describe Actors::ReleaseAppSeat, :app_seats, :ci_guard do
  let(:account) { create(:account) }
  let(:organisation) { create(:organisation, account: account) }
  let(:owner) { owner_of(account) }
  let(:person) { paid_member(organisation) }

  def release(person, by: owner)
    described_class.call(account: account, person: person, current_user: by)
  end

  before { book_seats(account, seats: 3) }

  it 'deletes the row and writes its line in the trail, with the organisation of the seat' do
    give_seat(account, person, through: organisation)
    result = nil

    expect { result = release(person) }
      .to change(AppSeat, :count).by(-1).and change(AppSeats::Event, :count).by(1)

    expect(result).to be_success
    expect(AppSeat.where(account: account, user: person)).to be_empty
    expect(AppSeats::Event.last).to have_attributes(account_id: account.id, user_id: person.id, action: 'released',
                                                    acted_by_id: owner.id, operator_email: nil,
                                                    organisation_id: organisation.id)
  end

  it 'keeps the seat when the trail cannot be written' do
    give_seat(account, person)
    allow(AppSeats::Event).to receive(:record!).and_raise(ActiveRecord::RecordInvalid.new(AppSeats::Event.new))

    expect { release(person) }.not_to change(AppSeat, :count)
  end

  # E4: more seats are taken than booked. Releasing has to work exactly then.
  it 'releases while the account is above its seats' do
    holders = Array.new(3) { paid_member(organisation) }
    holders.each { |holder| give_seat(account, holder) }
    AppSeats::Contract.where(account: account).update_all(seats: 1)

    expect(release(holders.first)).to be_success
    expect(account.app_seats.count).to eq(2)
  end

  it 'releases the seat of a person who is no paid user any more' do
    former = guest_member(organisation)
    give_seat(account, former)

    expect(release(former)).to be_success
  end

  it 'releases after the contract ended' do
    give_seat(account, person)
    AppSeats::Contract.where(account: account).update_all(revoked_at: Time.current, revoked_by_email: 'operator@example.com')

    expect(release(person)).to be_success
  end

  it 'refuses when the person holds no seat' do
    result = release(person)

    expect(result).not_to be_success
    expect(result.code).to eq(:not_assigned)
  end

  describe 'who may release' do
    let(:other_organisation) { create(:organisation, account: account) }
    let(:admin) { account_admin(organisation) }

    it 'lets an account admin release the seat of a person of their organisation' do
      give_seat(account, person)

      expect(release(person, by: admin)).to be_success
    end

    it 'lets an account admin release the seat of a member they deactivated, given through their organisation' do
      deactivated = paid_member(organisation, active: false)
      give_seat(account, deactivated, through: organisation)

      expect(release(deactivated, by: admin)).to be_success
    end

    it 'refuses an account admin for a former member who uses the seat through another organisation' do
      elsewhere = paid_member(other_organisation)
      paid_member(organisation, user: elsewhere, active: false)
      give_seat(account, elsewhere, through: other_organisation)
      result = nil

      expect { result = release(elsewhere, by: admin) }.not_to change(AppSeat, :count)
      expect(result.code).to eq(:forbidden)
    end

    it 'refuses an account admin for a person outside their organisations' do
      outsider = paid_member(other_organisation)
      give_seat(account, outsider)
      result = nil

      expect { result = release(outsider, by: admin) }.not_to change(AppSeat, :count)
      expect(result.code).to eq(:forbidden)
    end

    # The page asks AccountPolicy#show_app_seats? first, but an admin can lose the
    # role between that question and the lock. The actor decides by itself.
    it 'refuses a former account admin, also for a seat they gave' do
      removed = create(:user)
      give_seat(account, removed, by: admin, through: organisation)
      Membership.where(user_id: admin.id).update_all(active: false)
      result = nil

      expect { result = release(removed, by: admin) }.not_to change(AppSeats::Event, :count)
      expect(result.code).to eq(:forbidden)
      expect(AppSeat.where(account: account, user: removed)).to exist
    end

    it 'refuses a plain member, also for their own seat' do
      give_seat(account, person)

      expect(release(person, by: person).code).to eq(:forbidden)
      expect(AppSeat.where(user: person)).to exist
    end
  end
end
