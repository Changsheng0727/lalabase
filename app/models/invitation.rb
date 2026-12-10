# frozen_string_literal: true

# == Schema Information
#
# Table name: invitations
#
#  id              :uuid             not null, primary key
#  accepted_at     :datetime
#  email           :string
#  locale          :string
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

  # Chosen before the token can be distributed. A copied organisation invitation
  # must never become a credential for a private conversation.
  attr_readonly :conversation_only

  belongs_to :inviter, class_name: 'User', optional: true
  # The conversations this invitation was sent for: accepting it makes the
  # person a participant of each (Conversations::JoinByInvitation). Empty for
  # an invitation into the organisation alone.
  has_many :conversation_invitations, dependent: :delete_all

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :token, uniqueness: true, presence: true
  # Asked when the role is named, not at every save: an invitation whose role
  # lost its place later can still be accepted or withdrawn.
  validate :role_fits_the_invitation, if: :will_save_change_to_role_id?
  # The language the inviter chose: the mail is written in it, and the two pages
  # that take the token open in it (ApplicationController#request_locale). Empty for
  # an invitation sent before the column: the language of the request, as before.
  # Asked when it is named, like the role: an invitation whose language left the
  # configuration later can still be accepted or withdrawn (#known_locale skips it).
  validates :locale, inclusion: { in: ->(_invitation) { I18n.available_locales.map(&:to_s) } },
                     allow_nil: true, if: :will_save_change_to_locale?

  before_validation :generate_token, on: :create

  # How long a sent invitation stays acceptable. The single owner of the
  # threshold that out_of_date? and the redeemable scope both read, so the
  # instance check and the SQL check cannot drift apart.
  VALIDITY = 3.days

  scope :pending, -> { where(accepted_at: nil) }
  # Still open AND still in its TTL: the SQL twin of `!out_of_date? && accepted_at.nil?`.
  # A nil sent_at falls outside the range, so it is excluded, exactly like
  # out_of_date? treats it. For an invitation sent for conversations that is not yet
  # #acceptable?: that also asks for a period that runs (ConversationInvitation.running_at).
  scope :redeemable, -> { pending.where(sent_at: VALIDITY.ago..) }
  # The blanks #normalized_email strips around an address (String#strip, the
  # NUL aside: the database holds none).
  ADDRESS_BLANKS = " \t\n\v\f\r"
  # Sent to the address of an account, compared as #normalized_email compares
  # it, in SQL: the acceptance would find that account by it
  # (Actors::AcceptInvitation#user). Devise stores the address of an account
  # stripped and in lower case.
  scope :addressed_to_account, lambda { |user_id|
    where('LOWER(BTRIM(email, ?)) IN (?)', ADDRESS_BLANKS, User.unscoped.where(id: user_id).select(:email))
  }

  # The invitations no conversation sends any more: their last link row is gone
  # (Conversations::EndParticipation deletes what it left without one). Inside the
  # tenant like the link rows it reads.
  scope :sent_for_no_conversation, -> { where.not(id: ConversationInvitation.select(:invitation_id)) }

  # THE rule of an invitation a conversation leaves behind. Of `ids`, the open
  # invitations sent for conversations only that no link row holds any more are
  # deleted: once a person's participation ends (Conversations::EndParticipation)
  # and once a conversation is deleted (Conversation#destroy). One that another
  # conversation still holds and one that was accepted stay. Never waited for:
  # an acceptance locks the invitation before the conversation, every caller holds
  # the conversation, and waiting here would be the other order (SKIP LOCKED). An
  # acceptance that holds one finds nothing to join once the caller commits.
  # Inside the tenant like the link rows it reads. Returns the number deleted.
  def self.delete_left_by_conversations!(ids)
    return 0 if ids.empty?

    emptied = pending.where(conversation_only: true, id: ids).sent_for_no_conversation
                     .lock('FOR UPDATE SKIP LOCKED').pluck(:id)
    where(id: emptied).delete_all
  end

  # The invitations to one of `addresses` (as #normalized_email spells them), and
  # those to none of them.
  scope :addressed_to_any, ->(addresses) { where(normalized_email_node.in(addresses)) }
  scope :addressed_to_none_of, ->(addresses) { addresses.empty? ? all : where(normalized_email_node.not_in(addresses)) }

  # The stored address as #normalized_email reads it, in SQL: without the blanks
  # around it, in lower case.
  def self.normalized_email_node
    trimmed = Arel::Nodes::NamedFunction.new('BTRIM', [arel_table[:email], Arel::Nodes.build_quoted(ADDRESS_BLANKS)])
    Arel::Nodes::NamedFunction.new('LOWER', [trimmed])
  end

  attr_accessor :terms_accepted

  # The language of the invitation a request names with `token`, or nil. The ONE
  # reader for the language of a request, so it takes whatever the request sent:
  # only a text names an invitation (a hash, a list, a NUL byte the database
  # refuses to bind and bytes that are no UTF-8 name none), and none of them is an
  # error. The bytes are read as UTF-8, the way they are sent to the database: a
  # text that calls itself binary is valid in its own encoding whatever it holds.
  # Read without the tenant, because the pages that take a token have none.
  # An accepted or expired invitation still answers: its pages still open for the
  # token, and a form refused there is answered in that language.
  def self.locale_for_token(token)
    return unless token.is_a?(String)

    token = token.dup.force_encoding(Encoding::UTF_8)
    return unless token.valid_encoding? && token.present? && token.exclude?("\0")

    known_locale(ActsAsTenant.without_tenant { where(token: token).pick(:locale) })
  end

  # A stored language as I18n names it, or nil for none and for one the
  # application does not offer (any more).
  def self.known_locale(value)
    value.to_sym if value.present? && I18n.locale_available?(value)
  end

  def known_locale
    self.class.known_locale(locale)
  end

  # Changes the role or the language of a pending invitation, under the lock the
  # acceptance takes first (Actors::AcceptInvitation), so the two never cross: a
  # change that comes first is what the acceptance reads, and one that comes second
  # finds the invitation accepted and writes nothing. True when written. False with
  # nothing written for an invitation that was accepted (the record then says so)
  # and for a value the model refuses (`errors` say which). An invitation that was
  # withdrawn in between raises RecordNotFound.
  #
  # Only the invitation is locked, not the role it is given: a role deleted between
  # the check and the write is refused by the database, and that is answered like a
  # role that does not exist. The transaction is one of its own, so a caller's
  # transaction survives that refusal.
  def change_while_pending(**changes)
    changes.assert_valid_keys(:role, :locale)
    transaction(requires_new: true) do
      lock!
      next false if accepted?

      update(changes)
    end
  rescue ActiveRecord::InvalidForeignKey
    errors.add(:role, :invalid)
    false
  end

  def accepted?
    accepted_at.present?
  end

  # The ONLY expiry gate for token registrations (Users::RegistrationsController
  # asks it through #acceptable? on GET new and POST create). Conservative on nil:
  # an invitation that was never sent has nothing proving its freshness, so its
  # token must not work — and `nil < time` would crash the registration otherwise.
  # `at` is the moment asked about: Actors::AcceptInvitation asks it for the
  # moment it stamps as accepted_at, so the check and the conversations joined
  # (those whose period ran then) read one moment.
  def out_of_date?(at: Time.current)
    sent_at.nil? || sent_at < at - VALIDITY
  end

  # Whether its token can still bring its address in at `at`: not accepted, not
  # out of date and, sent for conversations, with a period that runs in one of
  # them (ConversationInvitation#sent_at). Its own sent_at is the newest of its
  # rows', and a deleted conversation takes its row along: that moment can outlast
  # every period that is left, and nothing could be joined then. Asked by the
  # sign-up form with a token and by Actors::AcceptInvitation. Read without the
  # tenant: the pages that take a token have none, and the rows are this
  # invitation's own.
  def acceptable?(at: Time.current)
    return false if accepted? || out_of_date?(at: at)
    return true unless conversation_only?

    ActsAsTenant.without_tenant { conversation_invitations.running_at(at).exists? }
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
