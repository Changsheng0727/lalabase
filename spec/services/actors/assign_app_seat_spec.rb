# frozen_string_literal: true

require 'rails_helper'

# What: giving one person an app seat of a billing account (Actors::AssignAppSeat).
# Why: seats are booked and paid for by number. Each refusal below is a way to hand out
#   more than was booked, to somebody who cannot have one, or by somebody who may not.
RSpec.describe Actors::AssignAppSeat, :app_seats, :ci_guard do
  include ActiveSupport::Testing::TimeHelpers

  let(:account) { create(:account) }
  let(:organisation) { create(:organisation, account: account) }
  let(:owner) { owner_of(account) }
  let(:person) { paid_member(organisation) }

  def assign(person, by: owner)
    described_class.call(account: account, person: person, current_user: by)
  end

  def expect_refused(result, code)
    expect(result).not_to be_success
    expect(result.code).to eq(code)
    expect(result.errors).to eq([I18n.t("services.actors.app_seats.#{code == :forbidden ? :not_allowed : code}")])
  end

  describe 'within the booked seats' do
    before { book_seats(account, seats: 2) }

    it 'writes the seat and its line in the trail for the owner' do
      result = nil

      expect { result = assign(person) }
        .to change(AppSeat, :count).by(1).and change(AppSeats::Event, :count).by(1)

      expect(result).to be_success
      expect(result.resource).to have_attributes(account_id: account.id, user_id: person.id, assigned_by_id: owner.id,
                                                 organisation_id: organisation.id)
      expect(AppSeats::Event.last).to have_attributes(account_id: account.id, user_id: person.id, action: 'assigned',
                                                      acted_by_id: owner.id, operator_email: nil,
                                                      organisation_id: organisation.id)
    end

    # The seat says whose it is (AppSeat#organisation): the organisation through
    # which the person is a paid user, the oldest such membership when there are several.
    it 'gives the seat through the organisation where the person is paid the longest' do
      other_organisation = create(:organisation, account: account)
      paid_member(other_organisation, user: person)
      member_since(organisation, person, 1.month.ago)
      member_since(other_organisation, person, 1.year.ago)

      expect(assign(person).resource.organisation_id).to eq(other_organisation.id)
    end

    it 'writes no seat when the trail cannot be written' do
      allow(AppSeats::Event).to receive(:record!).and_raise(ActiveRecord::RecordInvalid.new(AppSeats::Event.new))

      expect { assign(person) }.not_to change(AppSeat, :count)
    end

    it 'gives a seat while the contract is agreed and has not begun' do
      AppSeats::Contract.where(account: account).update_all(starts_at: 1.month.from_now)

      expect(assign(person)).to be_success
    end

    it 'refuses a second seat for the same person' do
      assign(person)

      expect { expect_refused(assign(person), :already_assigned) }.not_to change(AppSeat, :count)
    end
  end

  describe 'without a contract that stands' do
    it 'refuses an account that never booked seats' do
      expect { expect_refused(assign(person), :no_contract) }.not_to change(AppSeat, :count)
    end

    it 'refuses once the contract ended' do
      book_seats(account, seats: 2, starts_at: 2.months.ago, ends_at: 1.day.ago)

      expect_refused(assign(person), :no_contract)
    end

    it 'refuses once the contract was revoked' do
      book_seats(account, seats: 2).update!(revoked_at: 1.minute.ago, revoked_by_email: 'operator@example.com')

      expect_refused(assign(person), :no_contract)
    end
  end

  describe 'who can hold a seat' do
    before { book_seats(account, seats: 5) }

    it 'refuses a guest' do
      guest = guest_member(organisation)

      expect { expect_refused(assign(guest), :not_eligible) }.not_to change(AppSeat, :count)
    end

    it 'refuses a person who is no paid user of the account: a deactivated member' do
      deactivated = paid_member(organisation, active: false)

      expect_refused(assign(deactivated), :not_eligible)
    end

    it 'refuses a person who is a paid user of another account only' do
      elsewhere = paid_member(create(:organisation))

      expect_refused(assign(elsewhere), :not_eligible)
    end
  end

  describe 'a full account' do
    it 'refuses the seat after the last one' do
      book_seats(account, seats: 1)
      assign(paid_member(organisation))

      expect { expect_refused(assign(person), :no_seat_left) }.not_to change(AppSeat, :count)
    end

    # E4: the operator lowered the number below what is handed out. Everybody keeps
    # their seat, and nobody gets a new one until the count is below the number.
    it 'refuses a new seat while more are taken than booked, and keeps the ones that are' do
      contract = book_seats(account, seats: 3)
      holders = Array.new(3) { paid_member(organisation) }
      holders.each { |holder| give_seat(account, holder, by: owner) }
      contract.update!(seats: 2)

      expect { expect_refused(assign(person), :no_seat_left) }.not_to change(AppSeat, :count)
      expect(account.app_seats.pluck(:user_id)).to match_array(holders.map(&:id))
    end

    it 'gives a seat again once one was released' do
      book_seats(account, seats: 1)
      first = paid_member(organisation)
      assign(first)
      Actors::ReleaseAppSeat.call(account: account, person: first, current_user: owner)

      expect(assign(person)).to be_success
    end
  end

  # An erasure releases the seats of the account it erases, under the exclusive
  # lock of that account. A seat given in between would stay taken for good, so
  # the assignment waits for it: the person's lock first, then the account's row.
  describe 'against the erasure of the person' do
    it "takes the person's shared erasure lock before the row lock of the account" do
      book_seats(account, seats: 1)
      expect(PersonalDataErasure).to receive(:lock_account).with(person.id, shared: true).ordered.and_call_original
      expect(account).to receive(:lock!).ordered.and_call_original

      expect(assign(person)).to be_success
    end

    it 'refuses a person whose account was erased' do
      book_seats(account, seats: 1)
      person.soft_delete_and_anonymize!

      expect { expect(assign(person)).not_to be_success }.not_to change(AppSeat, :count)
    end
  end

  describe 'who may hand out a seat' do
    let(:other_organisation) { create(:organisation, account: account) }
    let(:admin) { account_admin(organisation) }

    before { book_seats(account, seats: 5) }

    it 'lets an account admin give a seat to a person of their organisation' do
      result = assign(person, by: admin)

      expect(result).to be_success
      expect(result.resource).to have_attributes(assigned_by_id: admin.id, organisation_id: organisation.id)
    end

    # Paid through another organisation, a guest here: that organisation's to give.
    it 'refuses an account admin for a guest of theirs who is a paid user through another organisation' do
      paid_elsewhere = paid_member(other_organisation)
      guest_member(organisation, user: paid_elsewhere)

      expect { expect_refused(assign(paid_elsewhere, by: admin), :not_eligible) }.not_to change(AppSeat, :count)
      expect(assign(paid_elsewhere)).to be_success
    end

    it 'refuses an account admin who assigns a person outside their organisations' do
      outsider = paid_member(other_organisation)

      expect { expect_refused(assign(outsider, by: admin), :forbidden) }.not_to change(AppSeat, :count)
    end

    # The answer must not tell an account admin whether somebody elsewhere is a paid user.
    it 'answers an account admin the same for a guest outside their organisations' do
      outside_guest = guest_member(other_organisation)

      expect_refused(assign(outside_guest, by: admin), :forbidden)
    end

    it 'refuses a plain member, also for themselves' do
      expect_refused(assign(person, by: person), :forbidden)
    end

    it 'refuses the account admin of another account' do
      foreign_admin = account_admin(create(:organisation))

      expect_refused(assign(person, by: foreign_admin), :forbidden)
    end

    it 'refuses a deactivated owner' do
      owner.update!(active: false)

      expect_refused(assign(person), :forbidden)
    end
  end

  # The contract in force is read once the locks are held. A request that waited
  # for them across the start of a smaller contract counts against that one.
  it 'counts against the contract that stands when it acts, not when it was made' do
    book_seats(account, seats: 2, starts_at: 1.month.ago, ends_at: 1.hour.from_now)
    book_seats(account, seats: 1, starts_at: 1.hour.from_now)
    give_seat(account, paid_member(organisation), by: owner)
    assignment = described_class.new(account: account, person: person, current_user: owner)

    travel 2.hours do
      expect { expect_refused(assignment.call, :no_seat_left) }.not_to change(AppSeat, :count)
    end
  end

  # `fallback: false`: the application falls back to German (config/initializers/i18n.rb),
  # and a missing English text would pass as its German twin.
  it 'says every refusal in German and in English' do
    %i[no_contract not_allowed not_eligible no_seat_left already_assigned not_assigned].each do |key|
      %i[de en].each do |locale|
        expect(I18n.t("services.actors.app_seats.#{key}", locale: locale, raise: true, fallback: false)).to be_present
      end
    end
  end
end
