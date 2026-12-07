# frozen_string_literal: true

# == Schema Information
#
# Table name: roles
#
#  id              :uuid             not null, primary key
#  billable        :boolean          default(TRUE), not null
#  description     :text
#  is_default      :boolean          default(FALSE)
#  title           :string           not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  organisation_id :uuid             not null
#
# Indexes
#
#  index_roles_on_organisation_id_and_title  (organisation_id,title) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (organisation_id => organisations.id)
#
class Role < ApplicationRecord
  acts_as_tenant(:organisation)

  # A billable flip moves the seats of every membership of this role at once,
  # and no membership is saved while it happens -- see the concern.
  include SeatRoleFlipRecording

  has_many :permissions, dependent: :destroy
  has_many :memberships, dependent: :nullify
  has_many :users, through: :memberships
  # An invitation names the role its acceptance gives. A role that pending
  # invitations carry is not deleted (RolesController#destroy); for every other
  # way a role goes, the invitation is left without one.
  has_many :invitations, dependent: :nullify

  validates :title, presence: true, uniqueness: { scope: :organisation_id }

  scope :default_roles, -> { where(is_default: true) }

  ACCOUNT_ADMIN_TITLE = 'account_admin'

  # The guest role (P8 of the conversations plan): the role somebody gets who
  # is invited into a conversation by address, for instance a customer. One per
  # organisation, made on first use (.guest_for), shown as "Gast". It is not
  # billable, so a guest takes no seat, and it holds no right when it is made:
  # a guest reads the conversations they take part in and whatever a project
  # grant gives them, nothing else. The roles page shows it and keeps its name,
  # its billable flag and its place outside the default (#guest_role_fixed).
  # Its rights are edited like those of any role, inside the rule every role
  # that is not billable obeys (FORBIDDEN_BILLABLE_FALSE_CATEGORIES).
  GUEST_TITLE = 'guest'

  # Raised by .guest_for when the organisation already has a billable role of
  # the reserved title (one written before the title was reserved): a guest
  # given that role would take a seat and its rights.
  class GuestTitleTaken < StandardError; end

  # Guest-Ceiling Verbotsliste (Plan doc/billing_agentur_konto_plan.md §4.3,
  # Fund F2) -- the only remaining HARD, blocking rule (everything else in
  # §4.3 is detection-only, s. Subscriptions::GuestCeiling). A billable: false
  # role may never carry org-admin rights or org-wide project access, since
  # that would make the org's guest-ceiling detection meaningless and let a
  # single "free" role administer the whole organisation.
  # accounts:  add_edit_delete_roles/create_account_admins/manage_users/
  #            remove_account_admins/close_account
  # projects:  create_new_projects/delete_projects/change_project_properties
  #            + every *_all_projects fine-grained permission
  FORBIDDEN_BILLABLE_FALSE_CATEGORIES = %w[accounts projects].freeze

  # What an invitation never carries: an invitation link can be forwarded, so
  # no role that holds a right of these categories travels in one. A list of
  # its own, not FORBIDDEN_BILLABLE_FALSE_CATEGORIES: an invitation may carry
  # project rights.
  INVITATION_FORBIDDEN_CATEGORIES = %w[accounts].freeze

  validate :guest_role_forbidden_state, if: -> { billable == false }
  validate :guest_role_fixed

  # Method to check whether this is an account admin
  def account_admin?
    title == ACCOUNT_ADMIN_TITLE
  end

  # The guest role of its organisation (GUEST_TITLE). Asked by the stored title:
  # a form that types the reserved name into another role is refused, not
  # taken for the guest role.
  def guest?
    title_in_database == GUEST_TITLE
  end

  # The guest role of `organisation`, made the first time it is asked for:
  # not billable, no right, not the default. Under the organisation as tenant.
  # Two callers at once meet at the unique index on (organisation, title), and
  # the second one reads the row the first one wrote.
  def self.guest_for(organisation)
    ActsAsTenant.with_tenant(organisation) do
      role = organisation.roles.find_by(title: GUEST_TITLE) || create_guest_role(organisation)
      raise GuestTitleTaken, "role #{role.id} has the guest title and is billable" if role.billable?

      role
    end
  end

  def self.create_guest_role(organisation)
    transaction(requires_new: true) do
      organisation.roles.create!(title: GUEST_TITLE, billable: false, is_default: false)
    end
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
    organisation.roles.find_by(title: GUEST_TITLE) || raise(e)
  end
  private_class_method :create_guest_role

  # Whether an invitation may carry this role. The ONE place that knows the
  # rule: the invitation form, its controller, Invitation, Permission and the
  # acceptance (Actors::AcceptInvitation) all ask here. No administration power
  # by invitation: not the account admin role, and no role with an allowed
  # right of INVITATION_FORBIDDEN_CATEGORIES. A stored row of an action the code
  # no longer knows counts as well, as it does for the guest rule.
  def grantable_by_invitation?
    return false if account_admin?

    permissions.load unless permissions.loaded?
    permissions.none? { |permission| permission.allowed && INVITATION_FORBIDDEN_CATEGORIES.include?(permission.category) }
  end

  # Find or create the account-admin role for an organisation
  def self.find_or_create_account_admin(organisation)
    role = organisation.roles.find_or_initialize_by(title: ACCOUNT_ADMIN_TITLE)
    if role.new_record?
      role.description = 'Administrator mit vollen Zugriffsrechten'
      role.save!
    end
    role
  end

  # Find the default role for an organisation
  def self.default_for_organisation(organisation)
    organisation.roles.default_roles.first
  end

  # Check the permission
  def has_permission?(category, action)
    return true if account_admin?

    permission_row_allows?(category, action)
  end

  # Whether a stored permission row of this role allows the action. Unlike
  # has_permission?, an account admin's implicit yes is left out: a policy that
  # names the admin rule itself (GlossaryPolicy) asks this, so its own admin
  # answer is the only door for an admin.
  def permission_row_allows?(category, action)
    permissions.load unless permissions.loaded?
    permissions.any? { |p| p.category == category.to_s && p.action == action.to_s && p.allowed }
  end

  private

  # The guest role keeps its name, stays outside the bill and is never the
  # default role (a default role that takes no seat would make every member
  # free). And no other role takes the reserved name while it is billable:
  # .guest_for would refuse it, and a person invited as a guest would get its
  # rights. Asked on a change only, so a role saved before stays savable.
  def guest_role_fixed
    if guest?
      errors.add(:title, :guest_title_fixed) if will_save_change_to_title?
      errors.add(:base, :guest_role_billable) if billable? && will_save_change_to_billable?
      errors.add(:base, :guest_role_not_default) if is_default? && will_save_change_to_is_default?
    elsif title == GUEST_TITLE && will_save_change_to_title? && billable?
      errors.add(:title, :reserved_for_guests)
    end
  end

  def guest_role_forbidden_state
    errors.add(:billable, :account_admin_cannot_be_non_billable) if account_admin?

    # persisted? is a performance shortcut, not a correctness guard: a new
    # (unsaved) Role has no persisted permissions to query yet -- skipping
    # the query here is just avoiding pointless work, never hiding a real
    # violation (Permission's OWN validation, s. permission.rb, still catches
    # a forbidden permission built in-memory on a new Role via autosave).
    return unless persisted?
    return unless permissions.where(category: FORBIDDEN_BILLABLE_FALSE_CATEGORIES, allowed: true).exists?

    errors.add(:billable, :forbidden_permission_present)
  end
end
