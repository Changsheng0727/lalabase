# frozen_string_literal: true

# What: the contract that books app seats for a billing account (AppSeats::Contract)
#   and its trail (AppSeats::ContractEvent).
# Why: the row says how many seats an account may hand out and for how long. Two rows
#   at once would make "revoked" and "how many" ambiguous, and a trail that can be
#   edited is no trail.
# Contract:
#   * in force from starts_at to the moment before ends_at, never when revoked
#   * one contract per account at any moment; spans are half-open, and a revoked one
#     covers its time only up to the revocation
#   * seats is a whole number of at least one, in the model and in the database
#   * an event is written once and never changed or deleted
require 'rails_helper'

RSpec.describe AppSeats::Contract do
  let(:account) { create(:account) }
  let(:operator_email) { 'operator@example.com' }
  let(:start) { Time.zone.parse('2027-01-01 00:00:00') }
  let(:finish) { Time.zone.parse('2027-02-01 00:00:00') }

  def book(account, starts_at: start, ends_at: finish, seats: 3)
    create(:app_seat_contract, account: account, starts_at: starts_at, ends_at: ends_at, seats: seats)
  end

  describe 'when it is in force' do
    let(:contract) { book(account) }

    it 'holds from its first moment to the last before its end' do
      expect(contract).not_to be_in_force(start - 1.second)
      expect(contract).to be_in_force(start)
      expect(contract).to be_in_force(finish - 1.second)
      expect(contract).not_to be_in_force(finish)
    end

    it 'is found by the scope at exactly those moments' do
      contract

      expect(described_class.in_force_at(start - 1.second)).to be_empty
      expect(described_class.in_force_at(start)).to contain_exactly(contract)
      expect(described_class.in_force_at(finish - 1.second)).to contain_exactly(contract)
      expect(described_class.in_force_at(finish)).to be_empty
    end

    it 'runs on without an end' do
      open_ended = book(create(:account), ends_at: nil)

      expect(open_ended).to be_in_force(start + 10.years)
      expect(described_class.in_force_at(start + 10.years)).to include(open_ended)
      expect(open_ended.last_day).to be_nil
    end

    it 'does not hold once revoked, whatever its end says' do
      contract.update!(revoked_at: start + 1.day, revoked_by_email: operator_email)

      expect(contract).not_to be_in_force(start + 2.days)
      expect(described_class.in_force_at(start + 2.days)).to be_empty
      expect(contract).to be_over(start + 2.days)
    end

    it 'names the day before its end as its last day' do
      expect(contract.last_day).to eq(Date.new(2027, 1, 31))
    end
  end

  describe 'the contract a page speaks of' do
    it 'is the one in force, before one that is agreed for later' do
      current = book(account)
      book(account, starts_at: finish, ends_at: nil, seats: 5)

      expect(described_class.standing_for(account, at: start + 1.day)).to eq(current)
    end

    it 'is the agreed one while none is in force yet' do
      agreed = book(account)

      expect(described_class.standing_for(account, at: start - 1.month)).to eq(agreed)
    end

    it 'is none once the contract ended or was revoked' do
      contract = book(account)

      expect(described_class.standing_for(account, at: finish)).to be_nil

      contract.update!(revoked_at: start + 1.day, revoked_by_email: operator_email)
      expect(described_class.standing_for(account, at: start + 2.days)).to be_nil
    end

    it 'is never the contract of another account' do
      book(create(:account))

      expect(described_class.standing_for(account, at: start + 1.day)).to be_nil
    end
  end

  describe 'the number of seats' do
    def with_seats(seats)
      described_class.new(account: account, seats: seats, starts_at: start, granted_by_email: operator_email)
    end

    it 'takes one seat and more' do
      expect(with_seats(1)).to be_valid
      expect(with_seats(250)).to be_valid
    end

    # One example per value: each validation reads the account's other
    # contracts, and a loop in one example would look like a read per row.
    { 'none' => 0, 'a negative number' => -1, 'a fraction' => 1.5, 'a missing value' => nil }.each do |name, seats|
      it "refuses #{name}" do
        contract = with_seats(seats)

        expect(contract).not_to be_valid
        expect(contract.errors[:seats]).to be_present
      end
    end

    it 'is refused by the database as well when it is below one' do
      contract = book(account)

      expect { contract.update_columns(seats: 0) }.to raise_error(ActiveRecord::StatementInvalid, /app_seat_contracts_seats_at_least_one/)
    end
  end

  describe 'validation' do
    it 'refuses an end that is not after the start' do
      contract = described_class.new(account: account, seats: 1, starts_at: start, ends_at: start, granted_by_email: operator_email)

      expect(contract).not_to be_valid
      expect(contract.errors.of_kind?(:ends_at, :not_after_start)).to be(true)
    end

    it 'needs who granted it' do
      expect(described_class.new(account: account, seats: 1, starts_at: start)).not_to be_valid
    end

    it 'takes a note of 255 characters and no longer one' do
      expect(build(:app_seat_contract, account: account, note: 'a' * 255)).to be_valid
      expect(build(:app_seat_contract, account: account, note: 'a' * 256)).not_to be_valid
    end

    it 'is refused by the database as well when the end is not after the start' do
      contract = book(account)

      expect { contract.update_columns(ends_at: start - 1.day) }.to raise_error(ActiveRecord::StatementInvalid)
    end

    # Each refusal is drawn from a contract of its own: one without time is never
    # checked for an overlap. `fallback: false`, because the application falls
    # back to German and a missing English text would pass as its German twin.
    %i[de en].each do |locale|
      it "says both refusals in #{locale}" do
        book(account)
        no_time = described_class.new(account: account, seats: 1, starts_at: start, ends_at: start, granted_by_email: operator_email)
        overlapping = described_class.new(account: account, seats: 1, starts_at: finish - 1.day, granted_by_email: operator_email)
        refusals = { no_time => %i[ends_at not_after_start], overlapping => %i[starts_at overlaps_another_contract] }

        I18n.with_locale(locale) do
          refusals.each do |contract, (attribute, kind)|
            expected = I18n.t("activerecord.errors.models.app_seats/contract.attributes.#{attribute}.#{kind}",
                              raise: true, fallback: false)

            expect(contract).not_to be_valid
            expect(contract.errors.where(attribute, kind).map(&:message)).to eq([expected])
          end
        end
      end
    end
  end

  describe 'one contract per account at any moment' do
    before { book(account) }

    def second(starts_at:, ends_at:)
      described_class.new(account: account, seats: 2, starts_at: starts_at, ends_at: ends_at, granted_by_email: operator_email)
    end

    it 'refuses one that begins inside another' do
      contract = second(starts_at: finish - 1.day, ends_at: nil)

      expect(contract).not_to be_valid
      expect(contract.errors.of_kind?(:starts_at, :overlaps_another_contract)).to be(true)
    end

    it 'refuses one that would run across another' do
      expect(second(starts_at: start - 1.month, ends_at: nil)).not_to be_valid
      expect(second(starts_at: start - 1.month, ends_at: start + 1.second)).not_to be_valid
    end

    it 'takes one that begins exactly where the other ends, and one that ends where it begins' do
      expect(second(starts_at: finish, ends_at: nil)).to be_valid
      expect(second(starts_at: start - 1.month, ends_at: start)).to be_valid
    end

    it 'takes one for another account at the same time' do
      other = described_class.new(account: create(:account), seats: 2, starts_at: start, granted_by_email: operator_email)

      expect(other).to be_valid
    end

    it 'takes a new one right after a revocation, although the revoked one ended later on paper' do
      described_class.where(account: account).update_all(revoked_at: start + 1.day, revoked_by_email: operator_email)

      expect(second(starts_at: start + 1.day, ends_at: nil)).to be_valid
      expect(second(starts_at: start + 12.hours, ends_at: nil)).not_to be_valid
    end
  end

  # A contract that was revoked before its first day covers no time at all.
  describe 'a contract revoked before it began' do
    before do
      create(:app_seat_contract, account: account, starts_at: start + 1.month,
                                 revoked_at: start + 10.hours, revoked_by_email: operator_email)
    end

    it 'does not stand in the way of one that begins before the revocation' do
      replacement = described_class.new(account: account, seats: 2, starts_at: start, granted_by_email: operator_email)

      expect(replacement).to be_valid
    end
  end

  describe AppSeats::ContractEvent do
    let(:contract) { create(:app_seat_contract, account: account) }
    let(:event) { described_class.record!(contract: contract, action: described_class::GRANTED, operator_email: operator_email) }

    it 'keeps the account as it was called and who did it' do
      expect(event).to have_attributes(account_id: account.id, account_name: account.name, operator_email: operator_email)
    end

    it 'is never changed' do
      expect { event.update!(operator_email: 'someone.else@example.com') }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end

    it 'is never deleted' do
      event

      expect { event.destroy }.not_to change(described_class, :count).from(1)
    end

    it 'knows a change of the seats and takes no action it does not know' do
      expect(described_class.record!(contract: contract, action: described_class::SEATS_CHANGED, operator_email: operator_email))
        .to be_persisted
      expect { described_class.record!(contract: contract, action: 'edited', operator_email: operator_email) }
        .to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'outlives the contract and the account it speaks of' do
      event

      expect { account.destroy! }.to change(AppSeats::Contract, :count).by(-1)
      expect(described_class.where(account_id: account.id).count).to eq(1)
    end
  end
end
