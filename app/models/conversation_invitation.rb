# frozen_string_literal: true

# One conversation an invitation was sent for. Accepting the invitation makes
# the invited person a participant of it (Actors::AcceptInvitation, through
# Conversations::JoinByInvitation): a person without an account is answered in
# a conversation by inviting them, and they take part from the moment they
# accept, never before (K16).
#
# The row names no person: the invited address is the invitation's. It says
# nothing about who reads the conversation; that stays Conversation.visible_to,
# and the person joins only through a participant row.
#
# The rows go with the conversation and with the invitation (database
# cascade): a withdrawn invitation brings nobody in.
#
# One invitation can be sent for several conversations (an address keeps one it
# can accept per organisation, Conversations::GuestInvitation), and its period
# runs per conversation: `sent_at` is the moment it was sent for THIS one (the
# start that named the address, or "Erneut einladen" here), and the period ends
# Invitation::VALIDITY later. Accepting the invitation joins the conversations
# whose period still ran at that moment (Conversations::JoinByInvitation). So
# nothing done in one conversation lengthens the invitation into another, and
# the line of a conversation says only what its own period says.
# The invitation's own sent_at is the newest of its rows' (every write that sends
# it sets both to one moment): its token works while one of them runs.
class ConversationInvitation < ApplicationRecord
  # Declared BEFORE acts_as_tenant, and held to the row's organisation by
  # same_organisation_references (see Conversation).
  TENANT_REFERENCES = %i[conversation invitation].freeze

  belongs_to :conversation
  belongs_to :invitation

  acts_as_tenant(:organisation)

  belongs_to :added_by, class_name: 'User', optional: true

  validates :invitation_id, uniqueness: { scope: :conversation_id }
  validates :sent_at, presence: true
  validate :same_organisation_references
  validate :invitation_is_for_conversations

  # Rows whose period ran at `moment` (now, or the moment an invitation was accepted).
  scope :running_at, ->(moment) { where(sent_at: (moment - Invitation::VALIDITY)..) }

  # The moment the period for this conversation ends.
  def expires_at
    sent_at + Invitation::VALIDITY
  end

  # Whether the invitation can bring its address into this conversation now: its
  # period here runs, and the invitation itself can still be accepted.
  def running?
    expires_at.future? && invitation.accepted_at.nil? && !invitation.out_of_date?
  end

  private

  def invitation_is_for_conversations
    errors.add(:invitation, :invalid) unless invitation&.conversation_only?
  end

  # The same check as in Conversation and the glossary, a copy on purpose.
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
end
