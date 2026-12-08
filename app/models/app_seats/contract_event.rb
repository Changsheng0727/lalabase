# frozen_string_literal: true

module AppSeats
  # One change to a contract: who granted it, who moved its end, who changed its
  # number of seats, who revoked it, with the values before and after. The trail
  # of something that is worth money, so it is append-only: a row is never
  # changed and never deleted, also not with the contract or the account it
  # speaks of (no foreign key, and the account's name as it was called).
  #
  # Written in the transaction of the change itself: a change without its row
  # does not happen.
  class ContractEvent < ApplicationRecord
    self.table_name = 'app_seat_contract_events'

    GRANTED = 'granted'
    END_CHANGED = 'end_changed'
    SEATS_CHANGED = 'seats_changed'
    REVOKED = 'revoked'
    ACTIONS = [GRANTED, END_CHANGED, SEATS_CHANGED, REVOKED].freeze

    validates :contract_id, :account_id, :account_name, :operator_email, presence: true
    validates :action, inclusion: { in: ACTIONS }

    before_destroy { throw :abort }

    scope :for_account, ->(account) { where(account_id: account.id).order(created_at: :desc, id: :desc) }

    # @param contract [AppSeats::Contract] as it stands AFTER the change
    # @param operator_email [String] the address of the operator who made it
    def self.record!(contract:, action:, operator_email:, details: {})
      create!(contract_id: contract.id, account_id: contract.account_id, account_name: contract.account.name,
              action: action, operator_email: operator_email, details: details)
    end

    def readonly?
      persisted?
    end
  end
end
