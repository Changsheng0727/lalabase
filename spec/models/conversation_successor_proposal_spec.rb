# frozen_string_literal: true

require 'rails_helper'

# What:  a successor proposed for a conversation: open while undecided, one open
#        proposal per conversation, a decision that is accepted or declined, the
#        conversation held to the row's organisation, ended by a new participant
#        row, and standing only while the candidate may join and the proposer is
#        an active member.
# Why:   the job writes proposals for conversations nobody looks at, and a
#        proposal is drawn and decided long after it was written: what it claims
#        must still hold then, and whoever joins settles the question.
RSpec.describe ConversationSuccessorProposal, type: :model do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:seat_role) { in_org { create(:role, organisation: organisation) } }
  let(:ada) { person('Ada', 'Admin') }
  let(:ben) { person('Ben', 'Berg') }
  let(:kim) { person('Kim', 'Klar') }
  let(:conversation) { conversation_with(ben) }

  after { ActsAsTenant.current_tenant = nil }

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role: seat_role, org: organisation, active: true)
    create(:user, first_name: first_name, last_name: last_name).tap do |user|
      in_org(org) { create(:membership, user: user, organisation: org, role: role, active: active) }
    end
  end

  def conversation_with(*people, org: organisation)
    in_org(org) do
      create(:conversation, organisation: org, creator: people.first).tap do |created|
        people.each { |user| create(:conversation_participant, conversation: created, user: user) }
      end
    end
  end

  def propose(candidate: kim, proposer: ada, on: conversation, **attributes)
    in_org(on.organisation) do
      described_class.create!(conversation: on, organisation: on.organisation, candidate: candidate,
                              proposed_by: proposer, **attributes)
    end
  end

  def membership_of(user) = Membership.find_by!(user_id: user.id, organisation_id: organisation.id)

  describe 'open and decided' do
    it 'is open while undecided, and one conversation holds one open proposal beside decided ones' do
      declined = propose(decision: 'declined', decided_by: ben, decided_at: Time.current)
      open = propose

      in_org do
        expect(described_class.undecided).to eq([open])
        expect(described_class.where(conversation: conversation)).to contain_exactly(open, declined)
      end
      expect { propose(candidate: ada) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'takes accepted and declined as a decision and refuses anything else, in the model and in the table' do
      proposal = propose
      in_org do
        expect(proposal.update(decision: 'accepted')).to be(true)
        expect(proposal.update(decision: 'maybe')).to be(false)
        expect(proposal.errors[:decision]).to be_present
        expect { proposal.update_column(:decision, 'maybe') }.to raise_error(ActiveRecord::StatementInvalid)
      end
    end
  end

  describe 'the organisation of its conversation' do
    it 'refuses a conversation of another organisation, with the tenant set and without' do
      foreign = conversation_with(person('Olga', 'Ost', role: in_org(other_organisation) { create(:role, organisation: other_organisation) },
                                                        org: other_organisation), org: other_organisation)

      in_org do
        proposal = described_class.new(conversation_id: foreign.id, organisation: organisation, candidate: kim, proposed_by: ada)
        expect(proposal).not_to be_valid
        expect(proposal.errors[:conversation]).to be_present
      end
      ActsAsTenant.without_tenant do
        proposal = described_class.new(conversation_id: foreign.id, organisation: organisation, candidate: kim, proposed_by: ada)
        expect(proposal).not_to be_valid
        expect(proposal.errors[:conversation]).to be_present
        expect(described_class.new(conversation_id: conversation.id, organisation: organisation, candidate: kim,
                                   proposed_by: ada)).to be_valid
      end
    end
  end

  describe 'a new participant row' do
    it 'ends the open proposal of its conversation and leaves a decided one and another conversation alone' do
      declined = propose(decision: 'declined', decided_by: ben, decided_at: Time.current)
      open = propose
      elsewhere = conversation_with(ben)
      other_open = propose(on: elsewhere)

      in_org { create(:conversation_participant, conversation: conversation, user: person('Dora', 'Dazu')) }

      ActsAsTenant.without_tenant do
        expect(described_class.exists?(open.id)).to be(false)
        expect(described_class.exists?(declined.id)).to be(true)
        expect(described_class.exists?(other_open.id)).to be(true)
      end
    end
  end

  describe '#standing?' do
    let(:guest) { person('Gus', 'Gast', role: Role.guest_for(organisation)) }

    it 'stands for a candidate with a seat and an active proposer, and not by each term of the rule' do
      expect(propose.standing?).to be(true)
      in_org { described_class.delete_all }

      expect(propose(candidate: guest).standing?).to be(false) # no seat
      in_org { described_class.delete_all }

      proposal = propose
      membership_of(kim).update_columns(active: false)
      expect(proposal.standing?).to be(false) # candidate deactivated
      membership_of(kim).update_columns(active: true)
      expect(proposal.standing?).to be(true)

      in_org { seat_role.update_columns(billable: false) }
      expect(proposal.standing?).to be(false) # the role lost its seat
      in_org { seat_role.update_columns(billable: true) }

      membership_of(ada).update_columns(active: false)
      expect(proposal.standing?).to be(false) # proposer deactivated
      membership_of(ada).update_columns(active: true)

      ada.update_columns(deleted_at: Time.current)
      expect(proposal.standing?).to be(false) # proposer's account erased
      ada.update_columns(deleted_at: nil)

      proposal.update_columns(proposed_by_id: nil)
      expect(proposal.standing?).to be(false) # proposer gone
    end

    it 'answers for its own organisation, whatever tenant is set' do
      proposal = propose
      in_org(other_organisation) { expect(proposal.standing?).to be(true) }
      expect(proposal.standing?).to be(true)
    end
  end
end
