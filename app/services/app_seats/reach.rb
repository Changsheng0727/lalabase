# frozen_string_literal: true

# Whose app seats one person sees in one billing account, and whom they may give
# a seat. The ONE owner of that rule: AppSeatPolicy::Scope, the actors that write a
# seat and the customer's page all ask here.
#
# Entry point: AppSeats::Reach.call(account:, viewer:), then the questions below.
#
# * The account's owner reaches everybody: every paid user of the account and
#   everybody who holds a seat.
# * An active account admin of a bundled organisation reaches the people of the
#   organisations they are account admin of, and nobody else. In the agency case
#   one account bundles organisations of different customers, and the account
#   admin of one must not read the names of another. They still see how many
#   seats are taken (#hidden_seat_count), without a name.
# * Anybody else reaches nobody.
#
# "Paid user" is the rule the seats of the account are counted by
# (Subscriptions::SeatCounter): an active membership with a billable role in
# one of its organisations. A guest is never one. Roles are read organisation
# by organisation under their own tenant; nothing here leaves the tenant scope.
module AppSeats
  class Reach
    def self.call(account:, viewer:)
      new(account: account, viewer: viewer)
    end

    def initialize(account:, viewer:)
      @account = account
      @viewer = viewer
    end

    # Whether the viewer has anything to do with the seats of this account. The
    # same answer as AccountPolicy#show_app_seats?.
    def any?
      whole_account? || organisations.any?
    end

    # The owner: every person of the account, whatever organisation.
    def whole_account?
      return @whole_account if defined?(@whole_account)

      @whole_account = usable_account?(@viewer) && @account.owner_id.present? && @account.owner_id == @viewer.id
    end

    # The organisations of the account whose people the viewer reaches.
    def organisations
      @organisations ||= if whole_account?
                           @account.organisations.order(:name).to_a
                         else
                           @account.organisations_administered_by(@viewer).sort_by(&:name)
                         end
    end

    # May the viewer give this person a seat: reached as an active member, and a
    # paid user of the account.
    def assignable?(person)
      within?(person) && paid?(person)
    end

    # Reached as somebody the viewer could give a seat, paid or not: the owner
    # reaches everybody, an account admin the active members of their
    # organisations.
    def within?(person)
      any? && (whole_account? || active_member_ids.include?(person.id))
    end

    def paid?(person)
      paid_user_ids.include?(person.id)
    end

    # Shown to the viewer, by name: whom they could give a seat, and who holds
    # one among the people they reach. For an account admin that includes a
    # member of their organisation who was deactivated since (the seat is
    # theirs to release), and never somebody without a row in it.
    def listed?(person)
      listed_user_ids.include?(person.id)
    end

    def listed_user_ids
      @listed_user_ids ||= if whole_account?
                             paid_user_ids | seat_user_ids
                           else
                             (paid_user_ids & active_member_ids) | (seat_user_ids & member_ids)
                           end
    end

    # Seats held by people the viewer is not shown: a number, never a name.
    def hidden_seat_count
      (seat_user_ids - listed_user_ids).size
    end

    def seat_count
      seat_user_ids.size
    end

    def paid_user_ids
      @paid_user_ids ||= Subscriptions::SeatCounter.new(@account).user_ids.to_set
    end

    # The organisations of the account in which each paid user is one, for the
    # page: { user_id => [organisation, ...] }, limited to what the viewer reaches.
    def paid_organisations_by_user
      @paid_organisations_by_user ||= begin
        reached = organisations.to_set(&:id)
        Subscriptions::SeatCounter.new(@account).user_ids_by_organisation.each_with_object({}) do |(organisation, user_ids), result|
          next unless reached.include?(organisation.id)

          user_ids.each { |user_id| (result[user_id] ||= []) << organisation }
        end
      end
    end

    private

    # The three conditions of Account#eligible_owner? and AccountPolicy#owner?,
    # spelled the same way: somebody who cannot sign in reaches nothing.
    def usable_account?(user)
      user.present? && user.active? && user.deleted_at.nil?
    end

    def seat_user_ids
      @seat_user_ids ||= @account.app_seats.pluck(:user_id).to_set
    end

    # Membership is not a tenant's (Role is), so the rows of the reached
    # organisations are read in one statement. Any state: a deactivated member
    # still has a row.
    def member_ids
      @member_ids ||= Membership.where(organisation_id: organisations.map(&:id)).pluck(:user_id).to_set
    end

    def active_member_ids
      @active_member_ids ||= Membership.active.where(organisation_id: organisations.map(&:id)).pluck(:user_id).to_set
    end
  end
end
