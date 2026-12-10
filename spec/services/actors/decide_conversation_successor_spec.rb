# frozen_string_literal: true

require 'rails_helper'

# What:  deciding a successor proposed for a conversation
#        (Actors::DecideConversationSuccessor): the person alone in it agrees,
#        and the candidate joins with the whole history, or declines, and
#        nothing is written but the decision.
# Why:   the decision lets somebody read correspondence they never took part
#        in. Only the person left alone decides, only while alone, and only the
#        proposal that stands; the history says who proposed and who agreed.
# How:   every refusal counts that nothing was written; the entry is read as
#        stored, so a name in it would show.
RSpec.describe Actors::DecideConversationSuccessor, type: :service do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:ada) { member_of }
  let(:ben) { member_of }
  let(:cleo) { member_of }
  let(:paula) { member_of(role: admin_role) }
  let(:conversation) { create(:conversation, creator: ada, title: 'Budget') }

  before do
    ActsAsTenant.current_tenant = organisation
    [ada, ben].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    create(:conversation_post, conversation: conversation, user: ada, body: 'Erste Nachricht')
    membership_of(ben).update_columns(active: false)
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after { ActsAsTenant.current_tenant = nil }

  def member_of(role: member_role, active: true)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role, active: active)
    User.find(user.id)
  end

  def membership_of(user) = Membership.find_by!(user_id: user.id, organisation_id: organisation.id)

  def propose(candidate: cleo, proposer: paula)
    create(:conversation_successor_proposal, conversation: conversation, candidate: candidate, proposed_by: proposer)
  end

  def decide(proposal, decision, as: ada)
    described_class.call(conversation: Conversation.find(conversation.id), proposal_id: proposal.id,
                         decision: decision, current_user: User.find(as.id))
  end

  def written = [ConversationPost.where(conversation_id: conversation.id).count, ConversationParticipant.count, Notification.count]

  describe 'agreeing' do
    it 'writes the entry, the participant row with the read mark at it, and decides the proposal' do
      proposal = propose

      result = decide(proposal, :accept)

      expect(result).to be_success
      entry = result.resource
      expect(entry.attributes.slice('kind', 'system_event', 'user_id', 'subject_user_id', 'second_user_id', 'origin'))
        .to eq('kind' => 'system', 'system_event' => described_class::SYSTEM_EVENT, 'user_id' => ada.id,
               'subject_user_id' => cleo.id, 'second_user_id' => paula.id, 'origin' => 'web')
      row = ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: cleo.id)
      expect([row.added_by_id, row.last_read_position]).to eq([ada.id, entry.position])
      expect(proposal.reload.slice(:decision, :decided_by_id)).to eq('decision' => 'accepted', 'decided_by_id' => ada.id)
      expect(proposal.decided_at).to be_present
      expect(Conversation.find(conversation.id).visible_to?(cleo)).to be(true)
      expect(Conversation.find(conversation.id).alone_for?(ada)).to be(false)
    end

    # An address may carry the id in capitals; it names the same proposal.
    it 'takes the id of the proposal in capitals as well' do
      proposal = propose

      result = described_class.call(conversation: Conversation.find(conversation.id), proposal_id: proposal.id.upcase,
                                    decision: :accept, current_user: User.find(ada.id))

      expect(result).to be_success
      expect(proposal.reload.decision).to eq('accepted')
    end

    it 'sends one live signal after the commit, and none when the transaction around it rolls back' do
      proposal = propose
      ApplicationRecord.transaction(requires_new: true) do
        expect(decide(proposal, :accept)).to be_success
        raise ActiveRecord::Rollback
      end
      expect(Conversations::LiveSignal).not_to have_received(:call)
      expect(proposal.reload.decision).to be_nil

      entry = decide(proposal, :accept).resource

      expect(Conversations::LiveSignal).to have_received(:call).once
                                                               .with(conversation_id: conversation.id, position: entry.position,
                                                                     organisation: organisation)
    end

    it 'marks the row the candidate kept from an earlier participation read' do
      create(:conversation_participant, conversation: conversation, user: cleo)
      posted = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Für Cleo' },
                                               current_user: ada)
      expect(posted).to be_success
      ConversationParticipant.where(conversation_id: conversation.id, user_id: cleo.id).delete_all
      kept = Notification.find_by!(recipient_id: cleo.id, notifiable_type: 'Conversation', notifiable_id: conversation.id)
      expect(kept.read_at).to be_nil
      proposal = propose

      expect(decide(proposal, :accept)).to be_success

      expect(kept.reload.read_at).to be_present
    end

    it 'refuses a candidate who takes part already, writing nothing' do
      proposal = propose(candidate: ada)
      before = written

      result = decide(proposal, :accept)

      expect(result.code).to eq(:already_participant)
      expect(written).to eq(before)
      expect(proposal.reload.decision).to be_nil
    end
  end

  describe 'declining' do
    it 'decides the proposal and writes nothing else, no signal' do
      proposal = propose
      before = written

      expect(decide(proposal, :decline)).to be_success

      expect(proposal.reload.slice(:decision, :decided_by_id)).to eq('decision' => 'declined', 'decided_by_id' => ada.id)
      expect(written).to eq(before)
      expect(Conversations::LiveSignal).not_to have_received(:call)
    end
  end

  describe 'refusals, each beside a decision that gets through' do
    it 'refuses once somebody else reads again' do
      proposal = propose
      membership_of(ben).update_columns(active: true)

      expect(decide(proposal, :accept).code).to eq(:not_alone)
      expect(proposal.reload.decision).to be_nil

      membership_of(ben).update_columns(active: false)
      expect(decide(proposal, :accept)).to be_success
    end

    it 'refuses somebody who does not read the conversation, the proposer and an account admin among them' do
      proposal = propose
      strangers = [paula, cleo, member_of]
      Prosopite.pause do # one decision per person, on purpose
        strangers.each { |stranger| expect(decide(proposal, :accept, as: stranger).code).to eq(:forbidden) }
      end
      expect(proposal.reload.decision).to be_nil
      expect(decide(proposal, :decline)).to be_success
    end

    it 'refuses nothing by the mark: a proposal in a conversation whose mark is set is decided as without it' do
      proposal = propose
      marked_at = 1.day.ago.change(usec: 0)
      conversation.update_columns(frozen_at: marked_at)

      expect(decide(proposal, :accept)).to be_success
      expect(proposal.reload.decision).to eq(ConversationSuccessorProposal::ACCEPTED)
      expect(Conversation.find(conversation.id).frozen_at).to eq(marked_at)
    end

    it 'refuses a proposal that was replaced, and takes the one that replaced it' do
      replaced = propose
      ConversationSuccessorProposal.where(id: replaced.id).delete_all
      newer = propose(candidate: member_of)

      expect(decide(replaced, :accept).code).to eq(:proposal_gone)
      expect(decide(newer, :decline)).to be_success
    end

    it 'refuses a proposal that was decided' do
      proposal = propose
      expect(decide(proposal, :decline)).to be_success

      expect(decide(proposal, :accept).code).to eq(:proposal_gone)
      expect(proposal.reload.decision).to eq('declined')
    end

    {
      'the candidate is deactivated' => ->(spec) { spec.membership_of(spec.cleo).update_columns(active: false) },
      'the candidate takes no seat' => ->(spec) { spec.membership_of(spec.cleo).update!(role: Role.guest_for(spec.organisation)) },
      'the proposer is deactivated' => ->(spec) { spec.membership_of(spec.paula).update_columns(active: false) }
    }.each do |label, change|
      it "refuses a proposal that does not stand: #{label}" do
        proposal = propose
        change.call(self)

        expect(decide(proposal, :accept).code).to eq(:proposal_gone)
        expect(ConversationParticipant.exists?(conversation_id: conversation.id, user_id: cleo.id)).to be(false)
      end
    end

    it 'refuses an id of a proposal of another conversation' do
      other = create(:conversation, creator: ada, title: 'Anderes')
      create(:conversation_participant, conversation: other, user: ada)
      elsewhere = create(:conversation_successor_proposal, conversation: other, candidate: cleo, proposed_by: paula)
      propose

      expect(decide(elsewhere, :accept).code).to eq(:proposal_gone)
      expect(elsewhere.reload.decision).to be_nil
    end
  end

  it 'takes the lock of the conversation, then the proposal row' do
    proposal = propose
    statements = capture_sql { decide(proposal, :accept) }

    locks = statements.grep(/FOR NO KEY UPDATE/)
    conversation_lock = locks.index { |sql| sql.include?('FROM "conversations"') }
    proposal_lock = locks.index { |sql| sql.include?('FROM "conversation_successor_proposals"') }
    expect([conversation_lock, proposal_lock]).to all(be_an(Integer)), locks.join("\n")
    expect(conversation_lock).to be < proposal_lock
  end
end
