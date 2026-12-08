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

  describe 'the organisation it was given through' do
    it 'is one of its account' do
      own = create(:organisation, account: account)
      foreign = create(:organisation, account: create(:account))

      expect(build(:app_seat, account: account, user: person, organisation: own)).to be_valid
      seat = build(:app_seat, account: account, user: person, organisation: foreign)
      expect(seat).not_to be_valid
      expect(seat.errors.of_kind?(:organisation, :not_of_the_account)).to be(true)
    end

    it 'may be none: the seat is the owner\'s then' do
      expect(build(:app_seat, account: account, user: person, organisation: nil)).to be_valid
    end

    # An organisation that moves to another account leaves its seats here; they
    # keep the organisation and stay valid.
    it 'stays valid when its organisation moved to another account' do
      own = create(:organisation, account: account)
      seat = create(:app_seat, account: account, user: person, organisation: own)
      own.update_columns(account_id: create(:account).id)

      expect(seat.reload).to be_valid
    end

    it 'lets the database forget the organisation when it is deleted, and keep the seat' do
      foreign_key = described_class.connection.foreign_keys(:app_seats).find { |key| key.column == 'organisation_id' }

      expect(foreign_key.to_table).to eq('organisations')
      expect(foreign_key.on_delete).to eq(:nullify)
    end

    %i[de en].each do |locale|
      it "says its refusal in #{locale}" do
        expect(I18n.t('activerecord.errors.models.app_seat.attributes.organisation.not_of_the_account',
                      locale: locale, raise: true, fallback: false)).to be_present
      end
    end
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

    it 'names the organisation of the seat, when it has one' do
      organisation = create(:organisation, account: account)

      expect(record(acted_by: owner, organisation_id: organisation.id)).to have_attributes(organisation_id: organisation.id)
      expect(record(acted_by: owner)).to have_attributes(organisation_id: nil)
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
