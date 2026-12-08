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

    # A guest of theirs who is paid through another organisation is that
    # organisation's: listed, the admin would learn that the person is paid
    # elsewhere in the account, and could give a seat that holds for all of it.
    it 'does not reach a guest of theirs who is a paid user through another organisation' do
      both = paid_member(org_b)
      guest_member(org_a, user: both)
      give_seat(account, both, through: org_b)
      reach = reach_of(admin_a)

      expect(reach.within?(both)).to be(true)
      expect(reach).not_to be_assignable(both)
      expect(reach).not_to be_listed(both)
      expect(reach.hidden_seat_count).to eq(1)
    end

    it 'is shown a deactivated member who holds a seat given through their organisation, and cannot give them one' do
      deactivated = paid_member(org_a, active: false)
      give_seat(account, deactivated, through: org_a)
      reach = reach_of(admin_a)

      expect(reach).to be_listed(deactivated)
      expect(reach).not_to be_assignable(deactivated)
    end

    # The seat says whose it is, not the row the holder still has somewhere.
    it 'is not shown a deactivated member of theirs whose seat was given through no organisation of theirs' do
      deactivated = paid_member(org_a, active: false)
      give_seat(account, deactivated)
      reach = reach_of(admin_a)

      expect(reach).not_to be_listed(deactivated)
      expect(reach.hidden_seat_count).to eq(1)
    end

    # The rule decides who keeps a seat in view once the holder is no paid user
    # through that organisation any more: the organisation it was given through.
    it 'keeps a seat given through their organisation in view after the holder is paid only elsewhere' do
      both = paid_member(org_a)
      paid_member(org_b, user: both)
      give_seat(account, both, through: org_a)
      Membership.where(organisation_id: org_a.id, user_id: both.id).update_all(active: false)

      expect(reach_of(admin_a)).to be_listed(both)
      expect(reach_of(admin_a)).not_to be_assignable(both)
      expect(reach_of(account_admin(org_b))).to be_listed(both)
    end

    # E2: an account admin gives and takes seats for the people of their own
    # organisations. Somebody who was deactivated there and uses the seat as a
    # paid user of another organisation is that organisation's.
    it 'is not shown a former member of theirs who uses the seat through another organisation' do
      elsewhere = paid_member(org_b)
      paid_member(org_a, user: elsewhere, active: false)
      give_seat(account, elsewhere, through: org_b)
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

    # A seat given through their organisation stays theirs to release once the
    # person has no row left, whoever of the account gave it.
    it 'is shown the seat of somebody without a row in the account when it was given through their organisation' do
      org_b
      removed = create(:user)
      give_seat(account, removed, by: owner, through: org_a)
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
      give_seat(account, removed, by: admin_a, through: org_a)
      Membership.where(user_id: admin_a.id).update_all(active: false)
      reach = reach_of(admin_a)

      expect(reach).not_to be_any
      expect(reach).not_to be_listed(removed)
      expect(reach.listed_user_ids).to be_empty
    end

    # Reaching every organisation says nothing about where a person came from:
    # their organisation may have moved to another account, and its people keep
    # their seats here. A seat given through no organisation stays a number.
    it 'is not shown a seat given through no organisation, although it reaches every organisation' do
      account_admin(org_b, user: admin_a)
      removed = create(:user)
      give_seat(account, removed, by: admin_a)
      reach = reach_of(admin_a)

      expect(reach).not_to be_listed(removed)
      expect(reach.hidden_seat_count).to eq(1)
    end

    it 'does not name the people of an organisation that moved to another account' do
      give_seat(account, person_b, by: owner, through: org_b)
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

  describe '#organisation_for' do
    it 'is the organisation through which the person is a paid user' do
      expect(reach_of(owner).organisation_for(person_b)).to eq(org_b)
      expect(reach_of(admin_a).organisation_for(person_a)).to eq(org_a)
    end

    it 'is the one with the oldest paid membership when there are several' do
      both = paid_member(org_a)
      paid_member(org_b, user: both)
      member_since(org_a, both, 1.month.ago)
      member_since(org_b, both, 1.year.ago)

      expect(reach_of(owner).organisation_for(both)).to eq(org_b)

      member_since(org_a, both, 2.years.ago)
      expect(reach_of(owner).organisation_for(both)).to eq(org_a)
    end

    it 'is only an organisation the viewer reaches' do
      both = paid_member(org_a)
      paid_member(org_b, user: both)
      member_since(org_b, both, 1.year.ago)

      expect(reach_of(admin_a).organisation_for(both)).to eq(org_a)
    end

    it 'is none for somebody the viewer cannot give a seat' do
      guest_paid_elsewhere = paid_member(org_b)
      guest_member(org_a, user: guest_paid_elsewhere)

      expect(reach_of(admin_a).organisation_for(guest_paid_elsewhere)).to be_nil
      expect(reach_of(person_a).organisation_for(person_a)).to be_nil
    end
  end

  # What the page of the seats says about a person: the owner learns whether
  # the seat opens anything in the account, an account admin only whether the
  # person is paid through their organisations.
  describe '#paid_for_viewer?' do
    it 'is paid anywhere in the account for the owner, and through their organisations for an account admin' do
      moved = paid_member(org_b)
      paid_member(org_a, user: moved, active: false)

      expect(reach_of(owner).paid_for_viewer?(moved)).to be(true)
      expect(reach_of(admin_a).paid_for_viewer?(moved)).to be(false)
      expect(reach_of(admin_a).paid_for_viewer?(person_a)).to be(true)
      expect(reach_of(owner).paid_for_viewer?(create(:user))).to be(false)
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
