# frozen_string_literal: true

# What: who holds an app seat of a billing account (AppSeat) and the trail of the
#   seats (AppSeats::Event).
# Why: a seat is one row per person and account; a second row would count one person
#   twice against the seats that are booked. The trail says who gave and who took a
#   seat, and has to survive both.
require 'rails_helper'

RSpec.describe AppSeat do
  let(:account) { create(:account) }
  let(:person) { create(:user) }
  let(:owner) { create(:user) }

  it 'is one row per person and account' do
    create(:app_seat, account: account, user: person)

    expect(build(:app_seat, account: account, user: person)).not_to be_valid
    expect(build(:app_seat, account: create(:account), user: person)).to be_valid
  end

  it 'is refused twice by the database as well' do
    create(:app_seat, account: account, user: person)
    second = build(:app_seat, account: account, user: person)

    expect { second.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it 'goes with its account' do
    create(:app_seat, account: account, user: person)

    expect { account.destroy! }.to change(described_class, :count).by(-1)
  end

  it 'hangs on the account and not on a contract' do
    contract = create(:app_seat_contract, account: account)
    seat = create(:app_seat, account: account, user: person)
    contract.update!(revoked_at: Time.current, revoked_by_email: 'operator@example.com')

    expect(account.app_seats.reload).to contain_exactly(seat)
  end

  describe AppSeats::Event do
    def record(**who)
      described_class.record!(account: account, person: person, action: described_class::ASSIGNED, **who)
    end

    it 'names the person of the account who acted' do
      expect(record(acted_by: owner)).to have_attributes(account_id: account.id, user_id: person.id,
                                                         acted_by_id: owner.id, operator_email: nil)
    end

    it 'names the operator who acted by address' do
      expect(record(operator_email: 'operator@example.com')).to have_attributes(acted_by_id: nil,
                                                                                operator_email: 'operator@example.com')
    end

    it 'takes exactly one of the two' do
      expect { record }.to raise_error(ActiveRecord::RecordInvalid)
      expect { record(acted_by: owner, operator_email: 'operator@example.com') }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'takes no action it does not know' do
      expect { described_class.record!(account: account, person: person, action: 'moved', acted_by: owner) }
        .to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'is never changed and never deleted' do
      event = record(acted_by: owner)

      expect { event.update!(action: described_class::RELEASED) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { event.destroy }.not_to change(described_class, :count).from(1)
    end

    it 'outlives the seat and the account it speaks of' do
      create(:app_seat, account: account, user: person)
      record(acted_by: owner)

      account.destroy!

      expect(described_class.where(account_id: account.id).count).to eq(1)
    end
  end
end
