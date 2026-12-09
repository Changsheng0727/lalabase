# frozen_string_literal: true

# One person in one conversation. The list of these rows, together with the
# active membership, IS the right to read (Conversation.visible_to).
#
# A row names an account: there is no participant without one. A participation
# ends by deleting the row; there is no "ended" flag that a reader could
# forget to ask. One step ends one, Conversations::EndParticipation (called by
# Actors::RemoveConversationParticipant), which folds the read mark into the
# conversation first.
#
# The other columns are this person's own state in the conversation: how far
# they have read (last_read_position, the position of the newest post they
# were shown; 0 for nothing), their own archive (archived_at), and the mail
# about it: mail_open_since, the time of the first unread message no mail has
# carried yet (the clock of the one open mail; empty when none is open), and
# mailed_up_to_position, the newest post a mail carried (0: none yet).
# Conversation#start_mail_clocks! starts the clock, Conversations::MailJob
# moves it forward to the oldest post still unread (when the one that started
# it was read meanwhile) and closes it, with or without a mail.
class ConversationParticipant < ApplicationRecord
  # The read mark was a time until 2026-11-30 and is a position now
  # (Conversation.take_post_position! says why). mailed_until was meant as the
  # time of the last mailed post and was never written; the mail goes by
  # position as well (mailed_up_to_position). Both columns are dropped by a
  # later migration.
  self.ignored_columns += %w[last_read_at mailed_until]

  # Declared BEFORE acts_as_tenant, and held to the row's organisation by
  # same_organisation_references (see Conversation).
  TENANT_REFERENCES = %i[conversation].freeze

  belongs_to :conversation

  acts_as_tenant(:organisation)

  # Users have no organisation of their own. The participant must be an active
  # member of this one when the row is written; who added them is a reference.
  belongs_to :user
  belongs_to :added_by, class_name: 'User', optional: true

  validates :user_id, uniqueness: { scope: :conversation_id }
  validate :same_organisation_references
  validate :user_must_be_active_member, if: -> { user_id.present? && will_save_change_to_user_id? }

  # Whoever joins a conversation, by any way in, settles a successor proposed
  # for it: its open proposals end (ConversationSuccessorProposal.end_open!).
  after_create :end_open_successor_proposals

  private

  def end_open_successor_proposals
    ConversationSuccessorProposal.end_open!(conversation_id: conversation_id, organisation_id: organisation_id)
  end

  # The same check as in Conversation and the glossary, a copy on purpose.
  # Read without the tenant's scope: a conversation of another organisation
  # must fail, not read as "no row".
  def same_organisation_references
    TENANT_REFERENCES.each do |name|
      reflection = self.class.reflect_on_association(name)
      reference = association(name)
      target = reference.target
      owner = if target&.new_record? && !reference.stale_target?
                target.organisation_id
              else
                id = public_send(reflection.foreign_key)
                next if id.blank? || !will_save_change_to_attribute?(reflection.foreign_key)

                ActsAsTenant.without_tenant { reflection.klass.unscoped.where(id: id).pick(:organisation_id) }
              end
      errors.add(name, :invalid) unless owner && owner == organisation_id
    end
  end

  # Membership carries no tenant, so the organisation is named here. Asked only
  # when the user changes (the rule of Person): a row stays savable when its
  # member is deactivated later, and the read rule hides the conversation from
  # them for as long.
  def user_must_be_active_member
    member = Membership.where(organisation_id: organisation_id, user_id: user_id, active: true).exists?
    errors.add(:user, :not_an_active_member) unless member
  end
end
