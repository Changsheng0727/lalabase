# frozen_string_literal: true

# Who may give or take the app seat of one person in one billing account.
# `record` is an AppSeat, saved or only built: the account and the person.
#
# The rule itself is AppSeats::Reach (the owner reaches everybody, an account
# admin the people of their own organisations); this class is how a controller
# asks it. Seats change nothing about the price, the number is booked by the
# operator, so handing them out is ordinary management and not the owner's
# alone.
class AppSeatPolicy < ApplicationPolicy
  def create?
    reach.assignable?(record.user)
  end

  def destroy?
    reach.listed?(record.user)
  end

  # The people of one account the user is shown by name. `scope` is the
  # ACCOUNT, not a relation: there is no list of app seat people without one.
  # A raw person id from a request is resolved through this relation, so
  # somebody outside it is answered like somebody who does not exist.
  class Scope < ApplicationPolicy::Scope
    def resolve
      User.where(id: AppSeats::Reach.call(account: scope, viewer: user).listed_user_ids.to_a)
    end
  end

  private

  def reach
    @reach ||= AppSeats::Reach.call(account: record.account, viewer: user)
  end
end
