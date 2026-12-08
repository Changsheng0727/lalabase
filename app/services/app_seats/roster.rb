# frozen_string_literal: true

# What the page of the app seats shows one viewer about one billing account
# (BillingAccounts::AppSeatsController): the numbers and one row per person
# the viewer is shown by name.
#
# WHO is shown is AppSeats::Reach and nothing else; this class reads what the
# page says about each of them, in a fixed number of statements whatever the
# number of people.
#
# The last sign-in of the app comes from the device tokens a person holds NOW
# (PersonalAccessToken, kind `app_session`, not revoked, not expired): the
# newest use among them, and only for somebody with a seat. Signing in makes a
# token and does not use it yet, so a token without a use counts by the moment
# it was made. A personal token is no app, and a device that was signed out no
# longer counts: without a date the page says "not signed in at the moment",
# which is true for somebody who never was and for somebody who no longer is.
#
# A seat outlives its contract. Without a contract in force or agreed the list
# holds only the people who still have a seat, so it can be released.
# Nothing else of a token leaves this class: no name of a device, no number
# of devices.
#
# Entry point: AppSeats::Roster.call(account:, viewer:)
module AppSeats
  class Roster
    # One person of the list. `seat` is their AppSeat or nil. `paid` is asked
    # within what the viewer reaches (AppSeats::Reach#paid_for_viewer?), and
    # `whole_account` says whether that is the account or the viewer's
    # organisations, so the page words the mark for what it knows.
    Row = Struct.new(:person, :organisations, :seat, :paid, :whole_account, :last_app_sign_in, keyword_init: true) do
      def seat?
        seat.present?
      end

      # Holds a seat and is no paid user within the viewer's reach: for the
      # owner, the seat stays taken and opens nothing until somebody releases
      # it. For an account admin it may still open something through another
      # organisation, and the row must not tell them which of the two it is.
      def seat_without_use?
        seat? && !paid
      end
    end

    # The use of a device token, or the moment it was made while it has none.
    LAST_USE = Arel.sql('COALESCE(personal_access_tokens.last_used_at, personal_access_tokens.created_at)')

    attr_reader :contract, :reach

    def self.call(account:, viewer:, now: Time.current)
      new(account: account, viewer: viewer, now: now)
    end

    def initialize(account:, viewer:, now: Time.current)
      @account = account
      @viewer = viewer
      @now = now
      @contract = AppSeats::Contract.standing_for(account, at: now)
      @reach = AppSeats::Reach.call(account: account, viewer: viewer)
    end

    def contracted?
      @contract.present?
    end

    def booked
      @contract&.seats.to_i
    end

    def taken
      @reach.seat_count
    end

    # More seats are taken than booked: the operator lowered the number.
    # Everybody keeps their seat, nobody gets a new one.
    def over?
      contracted? && taken > booked
    end

    def full?
      taken >= booked
    end

    # Seats of people the viewer is not shown: a number, never a name.
    def hidden
      @reach.hidden_seat_count
    end

    def rows
      @rows ||= people.map { |person| row_for(person) }
    end

    private

    def people
      ids = contracted? ? @reach.listed_user_ids.to_a : seats_by_user.keys
      User.where(id: ids).sort_by { |person| [person.display_name.to_s.downcase, person.id] }
    end

    def row_for(person)
      Row.new(person: person,
              organisations: organisations_of(person),
              seat: seats_by_user[person.id],
              paid: @reach.paid_for_viewer?(person),
              whole_account: @reach.whole_account?,
              last_app_sign_in: (app_sign_ins[person.id] if seats_by_user.key?(person.id)))
    end

    # Where the person is a paid user, within the viewer's reach; for somebody
    # who is none any more, where they still have a membership row.
    def organisations_of(person)
      @reach.paid_organisations_by_user[person.id].presence || member_organisations[person.id] || []
    end

    def seats_by_user
      @seats_by_user ||= @account.app_seats.where(user_id: @reach.listed_user_ids.to_a).index_by(&:user_id)
    end

    def app_sign_ins
      @app_sign_ins ||= PersonalAccessToken.active.app_sessions
                                           .where(user_id: seats_by_user.keys)
                                           .group(:user_id).maximum(LAST_USE)
    end

    # Membership is not a tenant's, so one statement reads the rows of every
    # organisation the viewer reaches.
    def member_organisations
      @member_organisations ||= begin
        by_id = @reach.organisations.index_by(&:id)
        Membership.where(organisation_id: by_id.keys, user_id: @reach.listed_user_ids.to_a)
                  .pluck(:user_id, :organisation_id)
                  .each_with_object({}) { |(user_id, organisation_id), result| (result[user_id] ||= []) << by_id[organisation_id] }
                  .transform_values { |organisations| organisations.sort_by(&:name) }
      end
    end
  end
end
