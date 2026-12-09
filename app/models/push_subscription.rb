# frozen_string_literal: true

# == Schema Information
#
# Table name: push_subscriptions
#
#  id                       :uuid             not null, primary key
#  auth_secret              :text
#  endpoint                 :text             not null
#  endpoint_digest          :string(64)       not null
#  failed_attempts          :integer          default(0), not null
#  first_failed_at          :datetime
#  last_delivered_at        :datetime
#  p256dh                   :string
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  personal_access_token_id :uuid             not null
#  user_id                  :uuid             not null
#
# Indexes
#
#  index_push_subscriptions_on_endpoint_digest           (endpoint_digest) UNIQUE
#  index_push_subscriptions_on_personal_access_token_id  (personal_access_token_id) UNIQUE
#  index_push_subscriptions_on_user_id                   (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (personal_access_token_id => personal_access_tokens.id)
#  fk_rails_...  (user_id => users.id)
#
# Where a client wants to hear about new notifications: one Web Push address
# (RFC 8030) for the access token it calls with. The core posts to it and never
# reads from it. Written by Actors::SavePushSubscription (PUT
# /api/v1/push_subscription), which checks the address first
# (Notifications::PushEndpoint).
#
# * One subscription per token and one per address. The same device signed in
#   under another token replaces the old row, so nobody gets the notifications
#   of whoever used the device before.
# * The address is a secret: it names the device. It is stored encrypted,
#   compared by endpoint_digest, and leaves the model only as #endpoint_host
#   (the answer, the data export). Never in a log or an error text.
# * p256dh and auth_secret are the keys of an encrypted body, for a later step.
#   Nothing writes them yet.
#
# Tenant-free, like PersonalAccessToken: it belongs to a person and a token,
# not to an organisation. The rows go with their token (has_one ...,
# dependent: :destroy), with an erased account (PersonalDataErasure) and, for a
# token that ended without a callback, with
# Notifications::PushSubscriptionPurgeJob.
class PushSubscription < ApplicationRecord
  belongs_to :user
  belongs_to :personal_access_token, inverse_of: :push_subscription

  encrypts :endpoint, deterministic: false
  encrypts :auth_secret, deterministic: false

  include TokenReencryptable
  reencrypts_tokens :endpoint, :auth_secret

  before_validation :digest_endpoint

  validates :endpoint, presence: true
  validates :endpoint_digest, presence: true, uniqueness: true
  validates :personal_access_token_id, uniqueness: true
  validate :token_of_the_same_person

  # The key a subscription is found by without reading the encrypted column.
  def self.digest(endpoint)
    Digest::SHA256.hexdigest(endpoint.to_s)
  end

  # The one part of the address that is shown: in the answer of the API and in
  # the data export.
  def endpoint_host
    URI.parse(endpoint.to_s).host
  rescue URI::InvalidURIError
    nil
  end

  private

  def digest_endpoint
    self.endpoint_digest = self.class.digest(endpoint) if endpoint.present?
  end

  def token_of_the_same_person
    return if personal_access_token.nil? || personal_access_token.user_id == user_id

    errors.add(:personal_access_token, :invalid)
  end
end
