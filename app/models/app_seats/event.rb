# frozen_string_literal: true

module AppSeats
  # One line in the trail of an account's seats: a person got a seat, or a seat
  # was released, and who did it. Either a person of the account (its owner, an
  # account admin) or an operator, who is named by address because an operator
  # is no user of the application. It names the organisation the seat was given
  # through (AppSeat#organisation), when the seat has one.
  #
  # Append-only like AppSeats::ContractEvent, and without foreign keys for the
  # same reason: the trail outlives the seat, and it holds no name and no
  # address of the person it speaks of.
  class Event < ApplicationRecord
    self.table_name = 'app_seat_events'

    ASSIGNED = 'assigned'
    RELEASED = 'released'
    ACTIONS = [ASSIGNED, RELEASED].freeze

    validates :account_id, :user_id, presence: true
    validates :action, inclusion: { in: ACTIONS }
    validate :one_actor

    before_destroy { throw :abort }

    scope :for_account, ->(account) { where(account_id: account.id).order(created_at: :desc, id: :desc) }

    # @param acted_by [User, nil] the person of the account who did it
    # @param operator_email [String, nil] the operator who did it; exactly one of the two
    # @param organisation_id [String, nil] the organisation the seat was given through
    def self.record!(account:, person:, action:, acted_by: nil, operator_email: nil, organisation_id: nil)
      create!(account_id: account.id, user_id: person.id, action: action,
              acted_by_id: acted_by&.id, operator_email: operator_email, organisation_id: organisation_id)
    end

    def readonly?
      persisted?
    end

    private

    def one_actor
      return if acted_by_id.present? ^ operator_email.present?

      errors.add(:base, :one_actor)
    end
  end
end
