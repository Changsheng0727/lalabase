# frozen_string_literal: true

module Subscriptions
  # Dedups a billable User across every Organisation of ONE Account -- D4.1:
  # dedup happens exclusively within an Account's own organisations, never
  # across Accounts (a User can independently be a billable seat in unrelated
  # Accounts at the same time; that is two business relationships, not double
  # counting).
  #
  # D5: iterates organisations individually via ActsAsTenant.with_tenant,
  # deliberately NOT a raw without_tenant cross-tenant query in this
  # money-relevant path (s. feedback_without_tenant_admin_only).
  #
  # D7: NO rescue per organisation. A broken organisation propagates its error
  # loudly and blocks the count for this Account, instead of silently
  # under-billing -- a still-skipped org would only surface as a wrong invoice
  # months later.
  class SeatCounter
    def initialize(account)
      @account = account
    end

    def call
      user_ids.count
    end

    # The paid users of the account, each once: the dedup step (D4.1). The SAME
    # user counts once, no matter how many of this account's organisations they
    # are a billable member of. AppSeats::Reach reads who can hold an app seat
    # from here, so "paid user" has one rule.
    def user_ids
      user_ids_by_organisation.values.flatten.uniq
    end

    # The same people, by the organisation that makes them a paid user:
    # { organisation => [user_id, ...] }. A user can stand under several.
    def user_ids_by_organisation
      @account.organisations.each_with_object({}) do |org, result|
        ActsAsTenant.with_tenant(org) do
          result[org] = billable_user_ids(org)
        end
      end
    end

    private

    def billable_user_ids(org)
      org.memberships
         .joins(:role)
         .where(active: true, roles: { billable: true })
         .pluck(:user_id)
    end
  end
end
