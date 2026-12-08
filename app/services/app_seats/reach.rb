# frozen_string_literal: true

# Whose app seats one person sees in one billing account, and whom they may give
# a seat. The ONE owner of that rule: AppSeatPolicy::Scope, the actors that write a
# seat and the customer's page all ask here.
#
# Entry point: AppSeats::Reach.call(account:, viewer:), then the questions below.
#
# * The account's owner reaches everybody: every paid user of the account and
#   everybody who holds a seat.
# * An active account admin of a bundled organisation reaches the people who
#   are paid users THROUGH the organisations they are account admin of, and the
#   seats given through those organisations (AppSeat#organisation), and nobody
#   else. In the agency case one account bundles organisations of different
#   customers, and the account admin of one must not read the names of another:
#   a guest of theirs who is paid through another organisation is that one's.
#   They still see how many seats are taken (#hidden_seat_count), without a name.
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
    # paid user through an organisation the viewer reaches.
    def assignable?(person)
      within?(person) && reached_paid_user_ids.include?(person.id)
    end

    # Reached as somebody the viewer could give a seat, paid or not: the owner
    # reaches everybody, an account admin the active members of their
    # organisations. Asked BEFORE #assignable? by Actors::AssignAppSeat, so a
    # refusal tells an admin nothing about people of other organisations.
    def within?(person)
      any? && (whole_account? || active_member_ids.include?(person.id))
    end

    # A paid user of the account, through whichever organisation: whether the
    # seat of this person opens anything.
    def paid?(person)
      paid_user_ids.include?(person.id)
    end

    # A paid user within what the viewer reaches: for the owner the account
    # (#paid?), for an account admin their organisations. What the page of the
    # seats says about a person, so a holder who is paid only through another
    # organisation now reads to an admin like one who is paid nowhere.
    def paid_for_viewer?(person)
      whole_account? ? paid?(person) : reached_paid_user_ids.include?(person.id)
    end

    # The organisation a seat for this person goes through (AppSeat#organisation):
    # among those the viewer reaches and the person is a paid user through, the
    # one with the person's oldest membership row. nil for somebody the viewer
    # cannot give a seat.
    def organisation_for(person)
      return unless assignable?(person)

      candidates = organisations.select { |organisation| paid_ids_by_organisation_id.fetch(organisation.id, []).include?(person.id) }
      oldest = Membership.where(user_id: person.id, organisation_id: candidates.map(&:id))
                         .order(:created_at, :id).pick(:organisation_id)
      candidates.find { |organisation| organisation.id == oldest }
    end

    # Shown to the viewer, by name: whom they could give a seat, and whose seat
    # is theirs to release. The owner is shown every paid user and every seat.
    #
    # An account admin is shown the paid users through their organisations, and
    # the holders of seats given through them, whatever became of the holder
    # since (deactivated, removed, paid only through another organisation now).
    # A seat given through no organisation, or through one that left the
    # account, is a number and the owner's to release, also when the admin
    # reaches every organisation that is left.
    #
    # All of this only while the viewer reaches the account at all (#any?):
    # giving a seat is no lasting right over it, and Actors::ReleaseAppSeat asks
    # this question alone.
    def listed?(person)
      listed_user_ids.include?(person.id)
    end

    def listed_user_ids
      @listed_user_ids ||= if whole_account?
                             paid_user_ids | seat_user_ids
                           elsif any?
                             reached_paid_user_ids | reached_seat_user_ids
                           else
                             Set.new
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
      @paid_user_ids ||= paid_by_organisation.values.flatten.to_set
    end

    # The paid users through the organisations the viewer reaches.
    def reached_paid_user_ids
      @reached_paid_user_ids ||= organisations.flat_map { |organisation| paid_ids_by_organisation_id.fetch(organisation.id, []) }.to_set
    end

    # The organisations of the account in which each paid user is one, for the
    # page: { user_id => [organisation, ...] }, limited to what the viewer reaches.
    def paid_organisations_by_user
      @paid_organisations_by_user ||= begin
        reached = organisations.to_set(&:id)
        paid_by_organisation.each_with_object({}) do |(organisation, user_ids), result|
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

    # SeatCounter reads every organisation of the account, one statement each;
    # both questions above are answered from one reading.
    def paid_by_organisation
      @paid_by_organisation ||= Subscriptions::SeatCounter.new(@account).user_ids_by_organisation
    end

    def paid_ids_by_organisation_id
      @paid_ids_by_organisation_id ||= paid_by_organisation.transform_keys(&:id)
    end

    def seat_user_ids
      @seat_user_ids ||= seats.to_set(&:first)
    end

    # [holder, the organisation it was given through] of every seat of the
    # account, read once.
    def seats
      @seats ||= @account.app_seats.pluck(:user_id, :organisation_id)
    end

    def reached_seat_user_ids
      reached = organisations.to_set(&:id)
      seats.filter_map { |user_id, organisation_id| user_id if reached.include?(organisation_id) }.to_set
    end

    # Membership is not a tenant's (Role is), so the rows of the reached
    # organisations are read in one statement.
    def active_member_ids
      @active_member_ids ||= Membership.active.where(organisation_id: organisations.map(&:id)).pluck(:user_id).to_set
    end
  end
end
