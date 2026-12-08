# frozen_string_literal: true

# One person holds an app seat of one billing account. The account's owner and
# its account admins hand the seats out (Actors::AssignAppSeat,
# Actors::ReleaseAppSeat); how many there are is the contract's
# (AppSeats::Contract, see there for why this is part of the open core).
#
# * A seat hangs on the ACCOUNT, not on a contract: when a contract ends and a
#   new one follows, the people keep their seats.
# * Releasing a seat deletes the row. There is no flag: a reader that forgot
#   "and not released" would be a bug, a missing row cannot be.
# * A person who stops being a paid user of the account keeps the row. The seat
#   stays taken and opens nothing until the customer releases it: freed by
#   itself, it could be given to somebody else, and a reactivation would leave
#   more people entitled than seats are paid for.
# * A seat names the organisation it was given through: one of the account in
#   which the person was a paid user then (AppSeats::Reach#organisation_for).
#   The account admins of that organisation see and release it. Without one
#   (given before the column, or its organisation was deleted) it is the
#   owner's. An organisation that moves to another account keeps its name
#   here; the admins of what stays reach it no longer.
#
# Tenant-free like Account.
class AppSeat < ApplicationRecord
  # How long the app may go on working for somebody whose seat was released:
  # the longest a proof that was handed out before the release stays valid.
  # The page says this number when a seat is released. The proof itself is not
  # issued by the core; whoever issues it holds the same number.
  RELEASE_GRACE_DAYS = 7

  belongs_to :account, inverse_of: :app_seats
  belongs_to :user
  # Who assigned it. Kept when that person's account goes: the trail
  # (AppSeats::Event) names them as well.
  belongs_to :assigned_by, class_name: 'User', optional: true
  belongs_to :organisation, optional: true

  validates :user_id, uniqueness: { scope: :account_id }
  # When the seat is given. A later move of the organisation to another
  # account leaves the seat valid: it stays where it was paid for.
  validate :organisation_of_the_account, on: :create

  private

  def organisation_of_the_account
    return if organisation.nil? || organisation.account_id == account_id

    errors.add(:organisation, :not_of_the_account)
  end
end
