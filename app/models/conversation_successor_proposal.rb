# frozen_string_literal: true

# A successor proposed for a conversation in which somebody is alone: an
# account admin names a candidate for the organisation
# (Organisations::ConversationSuccessionsController), a job writes one row per
# conversation in which somebody reads and is alone
# (Conversations::SuccessorProposalJob, through ConversationSuccessions.propose!),
# and that person accepts or declines it (Actors::DecideConversationSuccessor).
#
# * One open proposal per conversation (decision empty, a partial unique index):
#   a new one replaces it. A decided row stays, so a declined candidate is not
#   proposed there again.
# * Standing (#standing?) means: the candidate is an active member whose role
#   takes a seat (ConversationSuccessions.candidates_in), and the proposer is an
#   active member. Asked when the proposal is drawn and again when it is
#   decided. Nothing deletes a proposal because a membership ended.
# * A new participant row ends the open proposals of its conversation
#   (ConversationParticipant): whoever joins, the question is settled.
#
# The row says nothing about who reads the conversation: that stays
# Conversation.visible_to. It is read beside the models only
# (spec/architecture/conversation_visibility_guard_spec.rb), never counted or
# listed for an admin.
class ConversationSuccessorProposal < ApplicationRecord
  DECISIONS = %w[accepted declined].freeze
  ACCEPTED = 'accepted'
  DECLINED = 'declined'

  # Declared BEFORE acts_as_tenant, and held to the row's organisation by
  # same_organisation_references (see Conversation).
  TENANT_REFERENCES = %i[conversation].freeze

  belongs_to :conversation

  acts_as_tenant(:organisation)

  belongs_to :candidate, class_name: 'User'
  belongs_to :proposed_by, class_name: 'User', optional: true
  belongs_to :decided_by, class_name: 'User', optional: true

  validates :decision, inclusion: { in: DECISIONS }, allow_nil: true
  validate :same_organisation_references

  scope :undecided, -> { where(decision: nil) }

  # Ends the open proposals of a conversation: a person joined it
  # (ConversationParticipant), so the question is settled. Decided rows stay.
  # The caller holds the lock of the conversation row and wrote the participant
  # row; this deletes the proposal rows after them, the lock order of every
  # write of a proposal. Without the tenant: a participant row is written under
  # the tenant of its conversation, or under none.
  def self.end_open!(conversation_id:, organisation_id:)
    ActsAsTenant.without_tenant do
      where(conversation_id: conversation_id, organisation_id: organisation_id).undecided.delete_all
    end
  end

  # The candidate may still join (an active member whose role takes a seat),
  # and the proposer is still an active member with an account. A proposal
  # whose proposer's account is gone never stands.
  def standing?
    return false unless proposed_by_id

    ActsAsTenant.without_tenant do
      ConversationSuccessions.candidates_in(organisation_id).exists?(id: candidate_id) &&
        User.where(id: Membership.active.where(organisation_id: organisation_id).select(:user_id)).exists?(id: proposed_by_id)
    end
  end

  # The admin proposed themselves.
  def self_proposed?
    proposed_by_id == candidate_id
  end

  private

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

                ActsAsTenant.without_tenant { reflection.klass.where(id: id).pick(:organisation_id) }
              end
      errors.add(name, :invalid) unless owner && owner == organisation_id
    end
  end
end
