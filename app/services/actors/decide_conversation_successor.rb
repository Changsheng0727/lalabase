# frozen_string_literal: true

# Accepts or declines a successor proposed for a conversation
# (ConversationSuccessorProposal), on the notice above the reply field of the
# person who is alone in it.
#
# * Under the lock of the conversation row: the person reads the conversation
#   and is alone in it (ConversationPolicy#decide_successor?), it is not
#   closed, and the proposal is the open one of this conversation with this id
#   and still stands (#successor_proposal_for), locked. A proposal that was
#   replaced, decided or is gone refuses; so does one that does not stand any
#   more.
# * Accept: the candidate has no participant row, else refused. Then what
#   "+ Person" does (Actors::AddConversationParticipant): the entry
#   SYSTEM_EVENT (user: who agreed, subject_user: the candidate, second_user:
#   who proposed), the participant row with added_by who agreed and the read
#   mark at the entry, Conversations::ReadLeftRow, and the live signal after the
#   commit. The proposal is accepted first: the new participant row ends the
#   open proposals of its conversation (ConversationParticipant), and this one
#   is decided by then.
# * Decline: the proposal is declined. No entry, no signal, nobody is told. The
#   row stays, so the same candidate is not proposed here again.
#
# Lock order: the conversation row, the participant rows, the proposal row,
# then the newcomer's notification row.
module Actors
  class DecideConversationSuccessor < BaseActor
    SYSTEM_EVENT = 'successor_joined'
    DECISIONS = %i[accept decline].freeze

    def initialize(conversation:, proposal_id:, decision:, current_user:)
      super()
      @conversation = conversation
      @proposal_id = proposal_id
      @decision = decision.to_sym
      @current_user = current_user
    end

    def record
      @entry
    end

    def perform
      raise ArgumentError, "unknown decision: #{@decision}" unless DECISIONS.include?(@decision)

      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless @conversation.visible_to?(current_user)
        refuse!(:closed) if @conversation.frozen_at
        refuse!(:not_alone) unless ConversationPolicy.new(current_user, @conversation).decide_successor?

        proposal = locked_proposal || refuse!(:proposal_gone)
        @decision == :accept ? accept(proposal) : decline(proposal)
      end
    end

    private

    # The open proposal with this id, if it is the one the person may decide
    # now. Asked through #successor_proposal_for, the rule the notice draws by.
    def locked_proposal
      standing = @conversation.successor_proposal_for(current_user, alone: true)
      return nil unless standing && standing.id == @proposal_id.to_s.downcase

      @conversation.conversation_successor_proposals.undecided.lock('FOR NO KEY UPDATE').find_by(id: standing.id)
    end

    def accept(proposal)
      candidate = proposal.candidate
      refuse!(:already_participant) if @conversation.conversation_participants.exists?(user_id: candidate.id)

      decide!(proposal, ConversationSuccessorProposal::ACCEPTED)
      @entry = write_entry(candidate, proposal.proposed_by_id)
      @conversation.conversation_participants.create!(
        organisation: @conversation.organisation, user: candidate, added_by: current_user,
        last_read_position: @entry.position
      )
      Conversations::ReadLeftRow.call(conversation: @conversation, user: candidate)
    end

    def decline(proposal)
      decide!(proposal, ConversationSuccessorProposal::DECLINED)
    end

    def decide!(proposal, decision)
      proposal.update!(decision: decision, decided_by: current_user, decided_at: Time.current)
    end

    def write_entry(candidate, proposer_id)
      entry = @conversation.conversation_posts.create!(
        organisation: @conversation.organisation, user: current_user, subject_user: candidate,
        second_user_id: proposer_id, kind: 'system', system_event: SYSTEM_EVENT, origin: 'web'
      )
      @conversation.advance_last_post_at!(entry)
      entry
    end

    def enqueue_jobs
      return unless @entry

      conversation_id = @conversation.id
      position = @entry.position
      organisation = @conversation.organisation
      enqueue_after_commit do
        Conversations::LiveSignal.call(conversation_id: conversation_id, position: position, organisation: organisation)
      end
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
