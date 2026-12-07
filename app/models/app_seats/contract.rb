# frozen_string_literal: true

module AppSeats
  # The app seats one billing account has booked: a number of seats, from
  # `starts_at` until `ends_at` or until an operator revokes the contract. Which
  # people hold the seats is AppSeat; the account's owner and its account admins
  # decide that, not the operator.
  #
  # WHY THIS LIVES IN THE OPEN CORE, although the app is a paid add-on: the
  # customer hands the seats out on a page of the application
  # (BillingAccounts::AppSeatsController), and the operator console is never
  # loaded in the process that serves it. What stands here is bookkeeping (how
  # many seats, who has one), not a licence. A row in this table unlocks nothing:
  # only the licence service of the official instance signs a proof, with its own
  # key, and the app trusts that key alone. A self-hosted instance can write any
  # number of seats into its database and its users still get no proof.
  #
  # Nothing in the core creates, changes or revokes a contract. The operator
  # console does, through actors of its own that hold the account's row lock;
  # every change leaves an AppSeats::ContractEvent.
  #
  # `ends_at` is the first moment the contract no longer holds; nil means it runs
  # until someone ends it.
  #
  # Tenant-free like Account: a contract sits above organisations.
  class Contract < ApplicationRecord
    self.table_name = 'app_seat_contracts'

    belongs_to :account, inverse_of: :app_seat_contracts

    validates :seats, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
    validates :starts_at, presence: true
    validates :granted_by_email, presence: true
    validates :note, length: { maximum: 255 }
    validate :ends_after_start
    validate :no_overlap_within_account

    # In force at `time`: begun, not past its end, not revoked.
    scope :in_force_at, lambda { |time|
      where(revoked_at: nil)
        .where(arel_table[:starts_at].lteq(time))
        .where(arel_table[:ends_at].eq(nil).or(arel_table[:ends_at].gt(time)))
    }
    # Not over yet at `time`: in force, or agreed for later.
    scope :standing_at, lambda { |time|
      where(revoked_at: nil).where(arel_table[:ends_at].eq(nil).or(arel_table[:ends_at].gt(time)))
    }

    # The contract the customer's page speaks of: the one in force, else the next
    # one agreed. nil for an account without either.
    def self.standing_for(account, at: Time.current)
      where(account_id: account.id).standing_at(at).order(:starts_at, :id).first
    end

    def in_force?(time = Time.current)
      !revoked? && starts_at <= time && (ends_at.nil? || ends_at > time)
    end

    def revoked?
      revoked_at.present?
    end

    # Agreed, and not begun yet.
    def upcoming?(time = Time.current)
      !revoked? && starts_at > time
    end

    def over?(time = Time.current)
      revoked? || (ends_at.present? && ends_at <= time)
    end

    # The moment this contract stops covering time: its end, or the revocation
    # when that came first. nil for a contract that runs on.
    def effective_end
      [ends_at, revoked_at].compact.min
    end

    # Revoked before its first day: it never held, and stands in nobody's way.
    def covers_no_time?
      effective_end.present? && starts_at.present? && effective_end <= starts_at
    end

    # The last day the contract holds, nil when it runs on. `ends_at` is the
    # first moment it no longer does.
    def last_day
      ends_at && (ends_at - 1.second).to_date
    end

    private

    def ends_after_start
      return if starts_at.blank? || ends_at.blank? || ends_at > starts_at

      errors.add(:ends_at, :not_after_start)
    end

    # One contract per account at any moment. Two half-open spans [start, end)
    # overlap when each begins before the other ends; a span without an end
    # reaches past every later start. A revoked contract covers its time only up
    # to the revocation. The writers hold the account's row lock around this
    # check and the write, so two operators cannot both pass it.
    def no_overlap_within_account
      return if starts_at.blank? || account_id.blank?

      return if covers_no_time?

      others = self.class.where(account_id: account_id).where.not(id: id)
      overlapping = others.any? do |other|
        !other.covers_no_time? &&
          begins_before_end?(starts_at, other.effective_end) && begins_before_end?(other.starts_at, effective_end)
      end
      errors.add(:starts_at, :overlaps_another_contract) if overlapping
    end

    def begins_before_end?(start, finish)
      finish.nil? || start < finish
    end
  end
end
