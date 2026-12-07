# frozen_string_literal: true

module Actors
  # Takes the app seat of one person back: the row goes (there is no flag), and
  # the trail gets its line (AppSeats::Event).
  #
  # It works whatever the contract says, also while more seats are taken than
  # booked: releasing is the way back below the number.
  #
  # The device of that person keeps working until the proof it holds ends by
  # itself, at most seven days: a proof that works offline cannot be called back.
  #
  # Refused: `forbidden` when the acting person is not shown this person
  # (AppSeats::Reach#listed?), `not_assigned` when there is no seat to release.
  class ReleaseAppSeat < BaseActor
    def initialize(account:, person:, current_user:)
      super()
      @account = account
      @person = person
      @current_user = current_user
    end

    def perform
      @account.lock!
      reach = AppSeats::Reach.call(account: @account, viewer: current_user)
      refuse!(:not_allowed, code: :forbidden) unless reach.listed?(@person)
      @seat = @account.app_seats.find_by(user_id: @person.id)
      refuse!(:not_assigned) if @seat.nil?

      @seat.destroy!
      AppSeats::Event.record!(account: @account, person: @person, action: AppSeats::Event::RELEASED, acted_by: current_user)
    end

    def record
      @seat
    end

    private

    def refuse!(key, code: key)
      raise ActorError.new(I18n.t("services.actors.app_seats.#{key}"), code: code)
    end
  end
end
