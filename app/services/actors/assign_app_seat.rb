# frozen_string_literal: true

module Actors
  # Gives one person an app seat of a billing account: the seat (AppSeat) and its
  # line in the trail (AppSeats::Event), written together, both naming the
  # organisation the seat goes through (AppSeats::Reach#organisation_for).
  #
  # Everything is decided under the account's row lock, so two people who hand
  # out the last seat at the same moment cannot both pass the count: the second
  # waits, then finds the seat taken. In front of it stands the shared erasure
  # lock of the person: a seat is never given into a running erasure.
  #
  # Refused, each with its own code:
  # * `no_contract`: the account has booked no seats, neither in force nor
  #   agreed for later. With an agreed contract seats can be handed out already.
  # * `forbidden`: the acting person does not reach this person
  #   (AppSeats::Reach). Asked BEFORE whether the person is a paid user, so the
  #   answer tells an account admin nothing about people of other organisations.
  # * `not_eligible`: no paid user through an organisation the acting person
  #   reaches: a guest, a deactivated member, a guest here who is paid through
  #   another organisation (that one's to give).
  # * `already_assigned`
  # * `no_seat_left`: as many seats are taken as are booked, or more. More can
  #   be taken than booked after the operator lowered the number; everybody
  #   keeps their seat then, and nobody gets a new one until the count is below.
  #
  # The contract is read once the locks are held, at that moment: a request that
  # waited for them across the start of a smaller contract counts against that one.
  class AssignAppSeat < BaseActor
    def initialize(account:, person:, current_user:)
      super()
      @account = account
      @person = person
      @current_user = current_user
    end

    def perform
      # Before every other lock, as the erasure asks of a writer
      # (PersonalDataErasure): an erasure releases the seats of the account it
      # erases, and a seat written while it runs would stay taken for good.
      PersonalDataErasure.lock_account(@person.id, shared: true)
      @account.lock!
      contract = AppSeats::Contract.standing_for(@account)
      refuse!(:no_contract) if contract.nil?
      reach = AppSeats::Reach.call(account: @account, viewer: current_user)
      refuse!(:not_allowed, code: :forbidden) unless reach.within?(@person)
      refuse!(:not_eligible) unless reach.assignable?(@person)
      refuse!(:already_assigned) if @account.app_seats.exists?(user_id: @person.id)
      refuse!(:no_seat_left) if @account.app_seats.count >= contract.seats

      organisation = reach.organisation_for(@person)
      @seat = AppSeat.create!(account: @account, user: @person, assigned_by: current_user, organisation: organisation)
      AppSeats::Event.record!(account: @account, person: @person, action: AppSeats::Event::ASSIGNED,
                              acted_by: current_user, organisation_id: organisation.id)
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
