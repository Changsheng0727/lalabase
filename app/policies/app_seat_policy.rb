# frozen_string_literal: true

# Whose app seat somebody may see by name in one billing account. The rule is
# AppSeats::Reach (the owner reaches everybody, an account admin the people of
# their own organisations); this class is how a controller asks it for a
# lookup.
#
# There is no `create?` and no `destroy?` on purpose: whether one person may be
# given a seat or lose it is decided under the account's row lock, by
# Actors::AssignAppSeat and Actors::ReleaseAppSeat, which ask the same reach
# and answer with the reason. A second answer in front of them could only
# differ from theirs.
class AppSeatPolicy < ApplicationPolicy
  # The people of one account the user is shown by name. `scope` is the
  # ACCOUNT, not a relation: there is no list of app seat people without one.
  # A raw person id from a request is resolved through this relation, so
  # somebody outside it is answered like somebody who does not exist.
  class Scope < ApplicationPolicy::Scope
    def resolve
      User.where(id: AppSeats::Reach.call(account: scope, viewer: user).listed_user_ids.to_a)
    end
  end
end
