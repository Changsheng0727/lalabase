# frozen_string_literal: true

require 'rails_helper'

# What: whose app seats one person sees in a billing account and whom they may give
#   one (AppSeats::Reach).
# Why: one account can bundle organisations of different customers. The account admin
#   of one of them must not read a name of another, and must not hand a seat to
#   somebody there; the owner pays for all of them and reaches all.
RSpec.describe AppSeats::Reach, :app_seats, :ci_guard do
  let(:account) { create(:account) }
  let(:org_a) { create(:organisation, account: account, name: 'Alpha') }
  let(:org_b) { create(:organisation, account: account, name: 'Beta') }
  let(:owner) { owner_of(account) }
  let(:admin_a) { account_admin(org_a) }
  let(:person_a) { paid_member(org_a) }
  let(:person_b) { paid_member(org_b) }

  def reach_of(viewer)
    described_class.call(account: account, viewer: viewer)
  end

  before do
    person_a
    person_b
  end

  describe 'the owner' do
    it 'reaches every paid user of the account, whatever organisation' do
      reach = reach_of(owner)

      expect(reach).to be_any
      expect(reach).to be_whole_account
      expect(reach.organisations).to eq([org_a, org_b])
      expect(reach).to be_assignable(person_a)
      expect(reach).to be_assignable(person_b)
      expect(reach.listed_user_ids).to contain_exactly(person_a.id, person_b.id)
    end

    it 'reaches no guest and no deactivated member' do
      guest = guest_member(org_a)
      deactivated = paid_member(org_a, active: false)
      reach = reach_of(owner)

      expect(reach).not_to be_assignable(guest)
      expect(reach).not_to be_assignable(deactivated)
      expect(reach).not_to be_listed(guest)
    end

    it 'is shown who holds a seat although they are no paid user any more' do
      former = guest_member(org_a)
      give_seat(account, former)
      reach = reach_of(owner)

      expect(reach).to be_listed(former)
      expect(reach).not_to be_assignable(former)
      expect(reach.hidden_seat_count).to eq(0)
    end

    it 'reaches nobody of another account' do
      stranger = paid_member(create(:organisation))

      expect(reach_of(owner)).not_to be_assignable(stranger)
      expect(reach_of(owner)).not_to be_listed(stranger)
    end

    it 'reaches nothing once deactivated' do
      owner.update!(active: false)
      reach = reach_of(owner)

      expect(reach).not_to be_any
      expect(reach).not_to be_assignable(person_a)
      expect(reach.listed_user_ids).to be_empty
    end
  end

  describe 'an account admin of one organisation' do
    it 'reaches the people of that organisation and nobody else' do
      reach = reach_of(admin_a)

      expect(reach).to be_any
      expect(reach).not_to be_whole_account
      expect(reach.organisations).to eq([org_a])
      expect(reach).to be_assignable(person_a)
      expect(reach).not_to be_assignable(person_b)
      expect(reach.listed_user_ids).to contain_exactly(admin_a.id, person_a.id)
    end

    it 'counts the seats of people elsewhere without listing them' do
      give_seat(account, person_a)
      give_seat(account, person_b)
      reach = reach_of(admin_a)

      expect(reach.seat_count).to eq(2)
      expect(reach.hidden_seat_count).to eq(1)
      expect(reach).not_to be_listed(person_b)
    end

    it 'reaches somebody who is a paid user through another organisation and an active member of theirs' do
      both = paid_member(org_b)
      guest_member(org_a, user: both)

      expect(reach_of(admin_a)).to be_assignable(both)
    end

    it 'is shown a deactivated member of their organisation who still holds a seat, and cannot give them one' do
      deactivated = paid_member(org_a, active: false)
      give_seat(account, deactivated)
      reach = reach_of(admin_a)

      expect(reach).to be_listed(deactivated)
      expect(reach).not_to be_assignable(deactivated)
    end

    # E2: an account admin gives and takes seats for the people of their own
    # organisations. Somebody who was deactivated there and uses the seat as a
    # paid user of another organisation is that organisation's.
    it 'is not shown a former member of theirs who uses the seat through another organisation' do
      elsewhere = paid_member(org_b)
      paid_member(org_a, user: elsewhere, active: false)
      give_seat(account, elsewhere)
      reach = reach_of(admin_a)

      expect(reach).not_to be_listed(elsewhere)
      expect(reach.hidden_seat_count).to eq(1)
    end

    # A removed member has no row left. Their seat stays taken, and nobody but
    # the owner could tell an account admin of ONE organisation whose it was.
    it 'counts the seat of somebody without a row in the account as hidden while other organisations exist' do
      org_b
      removed = create(:user)
      give_seat(account, removed)
      reach = reach_of(admin_a)

      expect(reach).not_to be_listed(removed)
      expect(reach.hidden_seat_count).to eq(1)
    end

    # A seat an account admin gave is theirs to release, also once the person has
    # no row left: they knew the name when they gave it.
    it 'is shown the seat of somebody without a row in the account when it gave that seat itself' do
      org_b
      removed = create(:user)
      give_seat(account, removed, by: admin_a)
      reach = reach_of(admin_a)

      expect(reach).to be_listed(removed)
      expect(reach).not_to be_assignable(removed)
      expect(reach.hidden_seat_count).to eq(0)
    end

    # Giving a seat is no lasting right over it. Once the giver is no account
    # admin of the account any more, that seat is the owner's like every other:
    # the release actor asks #listed? alone, under the lock.
    it 'is shown nothing once it is no account admin any more, not even a seat it gave' do
      removed = create(:user)
      give_seat(account, removed, by: admin_a)
      Membership.where(user_id: admin_a.id).update_all(active: false)
      reach = reach_of(admin_a)

      expect(reach).not_to be_any
      expect(reach).not_to be_listed(removed)
      expect(reach.listed_user_ids).to be_empty
    end

    # Reaching every organisation says nothing about where a person came from:
    # their organisation may have moved to another account, and its people keep
    # their seats here. Somebody else's seat without a row stays a number.
    it 'is not shown such a seat that somebody else gave, although it reaches every organisation' do
      account_admin(org_b, user: admin_a)
      removed = create(:user)
      give_seat(account, removed, by: owner)
      reach = reach_of(admin_a)

      expect(reach).not_to be_listed(removed)
      expect(reach.hidden_seat_count).to eq(1)
    end

    it 'does not name the people of an organisation that moved to another account' do
      give_seat(account, person_b, by: owner)
      org_b.update_columns(account_id: create(:account).id)
      reach = reach_of(admin_a)

      expect(reach.organisations).to eq([org_a])
      expect(reach).not_to be_listed(person_b)
      expect(reach.hidden_seat_count).to eq(1)
    end

    it 'reaches both organisations when account admin of both' do
      account_admin(org_b, user: admin_a)

      expect(reach_of(admin_a).organisations).to eq([org_a, org_b])
      expect(reach_of(admin_a)).to be_assignable(person_b)
    end

    it 'names only the organisations it reaches for a person' do
      both = paid_member(org_a)
      paid_member(org_b, user: both)

      expect(reach_of(admin_a).paid_organisations_by_user[both.id]).to eq([org_a])
      expect(reach_of(owner).paid_organisations_by_user[both.id]).to contain_exactly(org_a, org_b)
    end
  end

  describe 'anybody else' do
    it 'reaches nobody as a plain member' do
      reach = reach_of(person_a)

      expect(reach).not_to be_any
      expect(reach).not_to be_assignable(person_a)
      expect(reach.listed_user_ids).to be_empty
    end

    it 'reaches nobody as the account admin of an organisation of another account' do
      foreign_admin = account_admin(create(:organisation))

      expect(reach_of(foreign_admin)).not_to be_any
      expect(reach_of(foreign_admin).listed_user_ids).to be_empty
    end

    it 'reaches nobody without a viewer' do
      give_seat(account, person_a)

      expect(reach_of(nil).listed_user_ids).to be_empty
    end
  end

  # SeatCounter reads every organisation of the account, one statement each.
  # Who is paid and where is one answer, read once per Reach.
  it 'reads the paid users of the account once, whatever it is asked' do
    allow(Subscriptions::SeatCounter).to receive(:new).and_call_original
    reach = reach_of(owner)

    reach.paid?(person_a)
    reach.listed_user_ids
    reach.paid_organisations_by_user

    expect(Subscriptions::SeatCounter).to have_received(:new).once
  end

  # AccountPolicy#show_app_seats? and this rule answer the same question from two
  # places: who has anything to do with the seats of the account.
  it 'agrees with AccountPolicy#show_app_seats? for every kind of person' do
    deactivated_owner = create(:user, active: false)
    people = [owner, admin_a, person_a, guest_member(org_a), create(:user), deactivated_owner]

    people.each do |person|
      expect(reach_of(person).any?).to eq(AccountPolicy.new(person, account).show_app_seats?), person.email
    end
  end
end
