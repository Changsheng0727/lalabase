# frozen_string_literal: true

# The push subscription of an access token (PUT, GET, DELETE
# /api/v1/push_subscription). The record is the TOKEN the request came with:
# the subscription is that token's, there is no id to name, and nobody reaches
# the subscription of another token.
#
# The token is its owner's by construction (it authenticated the request), so
# the rule is the owner check, kept here so a later caller with another token
# in hand cannot skip it. A read-only token never gets this far for a write:
# Api::V1::BaseController refuses it first (403 read_only).
class PushSubscriptionPolicy < ApplicationPolicy
  def show?
    owns_token?
  end

  def update?
    owns_token?
  end

  def destroy?
    owns_token?
  end

  private

  def owns_token?
    record.is_a?(PersonalAccessToken) && record.user_id == user.id
  end
end
