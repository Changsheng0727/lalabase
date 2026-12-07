# frozen_string_literal: true

# What the specs of the app seats share: members with a paid role, a guest role
# or the account admin role, the owner of an account, a booked contract.
# Invented people only.
module AppSeatsHelpers
  def paid_member(organisation, user: create(:user), active: true)
    member_with_role(organisation, user: user, billable: true, active: active)
  end

  def guest_member(organisation, user: create(:user))
    member_with_role(organisation, user: user, billable: false)
  end

  # An account admin is a paid user too: the role is always billable.
  def account_admin(organisation, user: create(:user))
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, active: true,
                          role: Role.find_or_create_account_admin(organisation))
    end
    user
  end

  def member_with_role(organisation, user:, billable:, active: true)
    ActsAsTenant.with_tenant(organisation) do
      role = create(:role, organisation: organisation, billable: billable)
      create(:membership, user: user, organisation: organisation, role: role, active: active)
    end
    user
  end

  # The owner of an account, without a membership anywhere: owning is enough.
  def owner_of(account, user: create(:user))
    account.update!(owner: user)
    user
  end

  def book_seats(account, seats:, starts_at: 1.day.ago, ends_at: nil)
    create(:app_seat_contract, account: account, seats: seats, starts_at: starts_at, ends_at: ends_at)
  end

  def give_seat(account, person, by: nil)
    create(:app_seat, account: account, user: person, assigned_by: by || create(:user))
  end
end

RSpec.configure do |config|
  config.include AppSeatsHelpers, :app_seats
end
