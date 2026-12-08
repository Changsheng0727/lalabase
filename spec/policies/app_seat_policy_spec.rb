# frozen_string_literal: true

require 'rails_helper'

# What: the lookup of a person on the page of the app seats (AppSeatPolicy::Scope).
# Why: a raw person id from a request is resolved through it. Somebody outside the
#   relation has to be answered like nobody, and the account bundles organisations
#   of different customers.
RSpec.describe AppSeatPolicy, :app_seats, :ci_guard, type: :policy do
  let(:account) { create(:account) }
  let(:organisation) { create(:organisation, account: account) }
  let(:sibling) { create(:organisation, account: account) }
  let!(:alpha_person) { paid_member(organisation) }
  let!(:beta_person) { paid_member(sibling) }

  def shown_to(viewer)
    described_class::Scope.new(viewer, account).resolve
  end

  it 'shows the owner every paid person of the account' do
    owner = owner_of(account)

    expect(shown_to(owner)).to contain_exactly(alpha_person, beta_person)
  end

  it 'shows an account admin the people of their own organisations' do
    admin = account_admin(organisation)

    expect(shown_to(admin)).to contain_exactly(alpha_person, admin)
  end

  it 'shows a person of another organisation who holds a seat to the owner only' do
    give_seat(account, beta_person)
    admin = account_admin(organisation)

    expect(shown_to(admin)).not_to include(beta_person)
    expect(shown_to(owner_of(account))).to include(beta_person)
  end

  it 'shows nobody to a plain member and to a stranger' do
    expect(shown_to(alpha_person)).to be_empty
    expect(shown_to(create(:user))).to be_empty
  end

  it 'never shows a guest' do
    guest = guest_member(organisation)

    expect(shown_to(owner_of(account))).not_to include(guest)
  end
end
