# frozen_string_literal: true

# == Schema Information
#
# Table name: invitations
#
#  id              :uuid             not null, primary key
#  accepted_at     :datetime
#  email           :string
#  sent_at         :datetime
#  token           :string
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  inviter_id      :uuid             not null
#  organisation_id :uuid             not null
#  role_id         :uuid
#
# Indexes
#
#  index_invitations_on_organisation_id  (organisation_id)
#  index_invitations_on_role_id          (role_id)
#  index_invitations_on_token            (token) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (role_id => roles.id) ON DELETE => nullify
#
class Invitation < ApplicationRecord
  # The role acceptance gives, or none: then the default role applies
  # (Actors::AcceptInvitation decides, and asks the rule again). Declared BEFORE
  # acts_as_tenant: the tenant check covers only associations it finds there.
  belongs_to :role, optional: true

  acts_as_tenant(:organisation)

  belongs_to :inviter, class_name: 'User', optional: true

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :token, uniqueness: true, presence: true
  # Asked when the role is named, not at every save: an invitation whose role
  # lost its place later can still be accepted or withdrawn.
  validate :role_fits_the_invitation, if: :will_save_change_to_role_id?

  before_validation :generate_token, on: :create

  # How long a sent invitation stays acceptable. The single owner of the
  # threshold that out_of_date? and the redeemable scope both read, so the
  # instance check and the SQL check cannot drift apart.
  VALIDITY = 3.days

  scope :pending, -> { where(accepted_at: nil) }
  # Still open AND still in its TTL, i.e. somebody can actually accept it. The
  # SQL twin of `!out_of_date? && accepted_at.nil?` (the controller's
  # valid_invitation). A nil sent_at falls outside the range, so it is excluded,
  # exactly like out_of_date? treats it.
  scope :redeemable, -> { pending.where(sent_at: VALIDITY.ago..) }

  attr_accessor :terms_accepted

  def accepted?
    accepted_at.present?
  end

  # The ONLY expiry gate for token registrations (Users::RegistrationsController
  # calls this on GET new and POST create). Conservative on nil: an invitation
  # that was never sent has nothing proving its freshness, so its token must
  # not work — and `nil < time` would crash the registration otherwise.
  def out_of_date?
    sent_at.nil? || sent_at < VALIDITY.ago
  end

  # The invited address the way Devise stores it (strip_whitespace_keys,
  # case_insensitive_keys). The single owner of the comparison, so the three
  # invitation paths cannot disagree about whether an address is the invited one.
  def normalized_email
    email.to_s.strip.downcase
  end

  def addressed_to?(other_email)
    normalized_email.present? && normalized_email == other_email.to_s.strip.downcase
  end

  private

  # Two rules for a named role. It is a role of this invitation's organisation:
  # read without the tenant's scope, so a role of another organisation fails
  # instead of reading as "no row", also where no tenant is set (the sign-up
  # form with a token) or another one is. And it is a role an invitation may
  # carry; the refusal is the one sentence the form shows too, as written.
  def role_fits_the_invitation
    return if role_id.blank?

    named = ActsAsTenant.without_tenant { Role.unscoped.find_by(id: role_id) }
    return errors.add(:role, :invalid) unless named && named.organisation_id == organisation_id

    errors.add(:base, I18n.t('member_management.invitation_role_refused')) unless named.grantable_by_invitation?
  end

  def generate_token
    self.token ||= SecureRandom.hex(10)
  end
end
