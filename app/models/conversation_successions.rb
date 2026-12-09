# frozen_string_literal: true

# The one write of a successor proposal (ConversationSuccessorProposal), for
# Conversations::SuccessorProposalJob: one conversation in which the person of
# a participant row reads and is alone, asked again under the locks.
#
# It lives beside the models because the conversation guard keeps every read
# of the conversation models outside app/models to Conversation.visible_to,
# which answers for one person (spec/architecture/conversation_visibility_guard_spec.rb);
# this asks for a row the job found, for nobody's eyes.
#
# Entry points: candidates_in, propose!
class ConversationSuccessions
  # The people who can be proposed in an organisation: its active members whose
  # role takes a seat (a billable role; never a guest), with an account that is
  # one. The one place of this rule (Conversations::SuccessorCandidates offers
  # it, ConversationSuccessorProposal#standing? asks it). Read without the
  # tenant: the roles are named by the organisation asked about, never through
  # the tenant of the request.
  def self.candidates_in(organisation_id)
    ActsAsTenant.without_tenant do
      seat_roles = Role.where(organisation_id: organisation_id, billable: true).select(:id)
      User.where(id: Membership.active.where(organisation_id: organisation_id, role_id: seat_roles).select(:user_id))
    end
  end

  # Under the caller's transaction and the tenant of the row's conversation:
  # locks the conversation, then the participant row, then the open proposal
  # (the order of every write of a proposal), and writes a proposal of
  # `candidate` by `proposer` when the person of the row still reads the
  # conversation and is alone in it (Conversation#alone_for?). Left out:
  # * a conversation in which the candidate has a participant row (the person
  #   who is alone among them, or somebody deactivated),
  # * one in which this candidate was declined before (a decided row stays),
  # * one whose open proposal names this candidate already and still stands
  #   (ConversationSuccessorProposal#standing?); one that does not stand shows
  #   nobody anything and is replaced like one of another candidate.
  # Else the open proposal goes and the new one is written. Returns the
  # conversation it wrote a proposal for, else nil.
  def self.propose!(row, candidate:, proposer:)
    conversation = Conversation.lock('FOR NO KEY UPDATE').find_by(id: row.conversation_id)
    participant = conversation && ConversationParticipant.lock('FOR NO KEY UPDATE').find_by(id: row.id)
    user = row.user
    return nil unless conversation && participant && user
    return nil unless conversation.visible_to?(user) && conversation.alone_for?(user)
    return nil if conversation.conversation_participants.exists?(user_id: candidate.id)

    proposals = ConversationSuccessorProposal.where(conversation_id: conversation.id)
    return nil if proposals.exists?(candidate_id: candidate.id, decision: ConversationSuccessorProposal::DECLINED)

    open = proposals.undecided.lock('FOR NO KEY UPDATE').first
    return nil if open&.candidate_id == candidate.id && open.standing?

    open&.delete
    ConversationSuccessorProposal.create!(conversation: conversation, organisation_id: conversation.organisation_id,
                                          candidate: candidate, proposed_by: proposer)
    conversation
  end
end
