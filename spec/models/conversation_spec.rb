# frozen_string_literal: true

require 'rails_helper'

# What: who reads a conversation. One rule, Conversation.visible_to: a participant row
#   AND an active membership in the conversation's organisation. Its two other ends,
#   #visible_to? and #visible_participants, and ConversationPost.visible_to answer the same.
# Why: a conversation holds correspondence with a client. No right on a project and no
#   admin role opens it, and somebody who was deactivated or removed reads nothing.
# How the examples are built: a refusal is only believed next to a yes. Each example that
#   says "sees nothing" first shows the same person seeing a conversation, so an empty
#   answer cannot come from broken test data. And a person is loaded fresh after their
#   membership changed: User#active_member_of_organisation? remembers a yes.
RSpec.describe Conversation, :ci_guard, type: :model do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:creator) { member_of(organisation) }
  let(:conversation) { create(:conversation, creator: creator) }
  let(:second_conversation) { create(:conversation, creator: creator, title: 'Rückfrage zur Rechnung') }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def role_in(org, **attributes)
    ActsAsTenant.with_tenant(org) { create(:role, organisation: org, **attributes) }
  end

  # A person with a membership in the organisation, loaded fresh.
  def member_of(org, active: true, role: nil)
    user = create(:user)
    create(:membership, user: user, organisation: org, role: role || role_in(org), active: active)
    User.find(user.id)
  end

  def membership_of(user, org = organisation)
    Membership.find_by!(user_id: user.id, organisation_id: org.id)
  end

  def fresh(user)
    User.find(user.id)
  end

  def take_part(user, in_conversation = conversation)
    create(:conversation_participant, conversation: in_conversation, organisation: in_conversation.organisation,
                                      user: user)
  end

  # What the scope lists for the person. Beside it the predicate and the list from the
  # other end are asked for every conversation of the tenant, also for one the person
  # does not take part in: the three must give the same answer, yes and no.
  def seen_by(user)
    listed = described_class.visible_to(user).to_a
    # One question per conversation is the point here, not an N+1 to report.
    Prosopite.pause do
      described_class.find_each do |each_conversation|
        expect(each_conversation.visible_to?(user)).to eq(listed.include?(each_conversation)),
                                                       "visible_to? disagrees with the scope for #{each_conversation.title}"
        next unless user

        expect(each_conversation.visible_participants.exists?(id: user.id)).to eq(listed.include?(each_conversation)),
                                                                               'visible_participants disagrees with the scope'
      end
    end
    listed
  end

  describe '.visible_to, the one read rule' do
    it 'shows a conversation to a participant who is an active member' do
      participant = member_of(organisation)
      take_part(participant)

      expect(seen_by(participant)).to contain_exactly(conversation)
    end

    it 'shows nothing of a conversation to an active member who does not take part in it' do
      member = member_of(organisation)
      take_part(member, second_conversation)
      conversation

      expect(seen_by(member)).to contain_exactly(second_conversation)
    end

    it 'shows nothing to an account admin who does not take part' do
      admin = member_of(organisation, role: role_in(organisation, title: Role::ACCOUNT_ADMIN_TITLE))
      take_part(admin, second_conversation)
      conversation

      expect(admin.account_admin_in?(organisation)).to be(true)
      expect(seen_by(admin)).to contain_exactly(second_conversation)
    end

    it 'shows nothing to a member with full access to the labelled project who does not take part' do
      project = create(:project, organisation: organisation)
      reader = member_of(organisation)
      create(:project_permission, user: reader, project: project, tickets_access: 'read_write',
                                  notes_access: 'read_write', chats_access: 'read_write',
                                  documents_access: 'read_write', members_access: 'read_write',
                                  documentation_access: 'read_write', meetings_access: 'read_write')
      labelled = create(:conversation, creator: creator, project: project, title: 'Zum Beispielprojekt')
      take_part(reader, second_conversation)

      expect(ProjectPolicy.new(reader, project).show?).to be(true)
      expect(labelled.project).to eq(project)
      expect(seen_by(reader)).to contain_exactly(second_conversation)
    end

    it 'shows nothing to a participant whose membership is deactivated, and shows it again once it is active' do
      participant = member_of(organisation)
      take_part(participant)
      expect(seen_by(participant)).to contain_exactly(conversation)

      membership_of(participant).update!(active: false)
      expect(seen_by(fresh(participant))).to be_empty

      membership_of(participant).update!(active: true)
      expect(seen_by(fresh(participant))).to contain_exactly(conversation)
    end

    # The end of a membership ends its participations
    # (ConversationParticipationRelease); a row that stands without one was left
    # behind (removed without callbacks here), and the rule hides it all the same.
    it 'shows nothing to a participant whose membership is gone' do
      participant = member_of(organisation)
      row = take_part(participant)
      expect(seen_by(participant)).to contain_exactly(conversation)

      Membership.where(id: membership_of(participant).id).delete_all

      expect(described_class.where(id: conversation.id)).to exist
      expect(row.reload.user_id).to eq(participant.id)
      expect(seen_by(fresh(participant))).to be_empty
    end

    it 'shows nothing to somebody whose participant row is gone' do
      participant = member_of(organisation)
      row = take_part(participant)
      expect(seen_by(participant)).to contain_exactly(conversation)

      row.destroy!

      expect(fresh(participant).active_member_of_organisation?(organisation)).to be(true)
      expect(seen_by(fresh(participant))).to be_empty
    end

    it 'is empty for nobody, without an error' do
      take_part(creator)
      expect(seen_by(creator)).to contain_exactly(conversation)

      expect(seen_by(nil)).to be_empty
      expect(conversation.visible_to?(nil)).to be(false)
      expect(build(:conversation, creator: creator).visible_to?(creator)).to be(false)
    end

    # No path of the application leaves this state behind: both ways of erasing an
    # account remove its memberships first. The two ends of the rule agree in it all the same.
    it 'shows nothing to an account that is deleted, even with its row and its membership still there' do
      participant = member_of(organisation)
      take_part(participant)
      expect(seen_by(participant)).to contain_exactly(conversation)

      User.where(id: participant.id).update_all(deleted_at: Time.current)
      deleted = User.with_deleted.find(participant.id)

      expect(membership_of(deleted).active).to be(true)
      expect(conversation.conversation_participants.exists?(user_id: deleted.id)).to be(true)
      expect(seen_by(deleted)).to be_empty
      expect(seen_by(participant)).to be_empty
      expect(conversation.visible_participants.exists?(id: deleted.id)).to be(false)
    end

    # The tenant stamps a new row. A row that carries another organisation than its
    # conversation can only be written past the model, and it opens nothing on either side.
    it 'shows nothing through a participant row that stands in another organisation than the conversation' do
      person = member_of(organisation)
      create(:membership, user: person, organisation: other_organisation, role: role_in(other_organisation))
      row = take_part(person)
      expect(seen_by(fresh(person))).to contain_exactly(conversation)

      ConversationParticipant.where(id: row.id).update_all(organisation_id: other_organisation.id)

      expect(seen_by(fresh(person))).to be_empty
      ActsAsTenant.with_tenant(other_organisation) do
        expect(described_class.visible_to(fresh(person))).to be_empty
      end
    end

    it 'shows under each tenant the conversations of that organisation only, and asks the membership there' do
      person = member_of(organisation)
      create(:membership, user: person, organisation: other_organisation, role: role_in(other_organisation))
      take_part(person)
      foreign = ActsAsTenant.with_tenant(other_organisation) do
        there = create(:conversation, creator: member_of(other_organisation), title: 'In der anderen Organisation')
        take_part(person, there)
        there
      end

      expect(described_class.visible_to(fresh(person))).to contain_exactly(conversation)
      ActsAsTenant.with_tenant(other_organisation) do
        expect(described_class.visible_to(fresh(person))).to contain_exactly(foreign)
      end

      membership_of(person, organisation).update!(active: false)

      expect(fresh(person).active_member_of_organisation?(other_organisation)).to be(true)
      expect(seen_by(fresh(person))).to be_empty
      ActsAsTenant.with_tenant(other_organisation) do
        expect(described_class.visible_to(fresh(person))).to contain_exactly(foreign)
      end
    end

    it 'lists each conversation once and chains like any relation' do
      participant = member_of(organisation)
      colleague = member_of(organisation)
      take_part(participant)
      take_part(colleague)
      take_part(creator)
      take_part(participant, second_conversation)
      conversation.update!(last_post_at: 2.days.ago)
      second_conversation.update!(last_post_at: 1.day.ago)

      visible = described_class.visible_to(participant)

      expect(visible).to be_a(ActiveRecord::Relation)
      expect(visible.to_a).to contain_exactly(conversation, second_conversation)
      expect(visible.count).to eq(2)
      expect(visible.where(title: second_conversation.title)).to contain_exactly(second_conversation)
      expect(visible.order(last_post_at: :desc).to_a).to eq([second_conversation, conversation])
      expect(visible.merge(described_class.where(id: conversation.id))).to contain_exactly(conversation)
      expect(described_class.where(id: conversation.id).visible_to(colleague)).to contain_exactly(conversation)
      expect(described_class.where(id: second_conversation.id).visible_to(colleague)).to be_empty
    end
  end

  describe '#visible_participants, the same rule from the other end' do
    it 'is a relation of users: the participants of this conversation who are active members now' do
      active = member_of(organisation)
      deactivated = member_of(organisation)
      removed = member_of(organisation)
      bystander = member_of(organisation)
      elsewhere = member_of(organisation)
      rows = [take_part(active)]
      rows << take_part(deactivated)
      rows << take_part(removed)
      take_part(elsewhere, second_conversation)
      membership_of(deactivated).update!(active: false)
      membership_of(removed).destroy!

      participants = conversation.visible_participants

      expect(participants).to be_a(ActiveRecord::Relation)
      expect(participants.klass).to eq(User)
      expect(participants).to contain_exactly(active)
      expect(participants).not_to include(bystander)
      # An active member who takes part in ANOTHER conversation of the same organisation
      # is nobody to tell about this one.
      expect(second_conversation.visible_participants).to contain_exactly(elsewhere)
      expect(participants).not_to include(elsewhere)
      expect(rows.map(&:user_id)).to contain_exactly(active.id, deactivated.id, removed.id)
      # For every participant row: in the list exactly when the scope shows the conversation.
      expect(described_class.visible_to(fresh(active)).exists?(conversation.id)).to be(true)
      expect(participants.exists?(id: active.id)).to be(true)
      expect(described_class.visible_to(fresh(deactivated)).exists?(conversation.id)).to be(false)
      expect(participants.exists?(id: deactivated.id)).to be(false)
      expect(described_class.visible_to(fresh(removed)).exists?(conversation.id)).to be(false)
      expect(participants.exists?(id: removed.id)).to be(false)
    end
  end

  # The handover list of a person (?handover=1): the conversations in which, without
  # them, at most one other person would stay. Each "no" stands beside a "yes" for
  # the same person in the same state, so an empty list cannot come from the data.
  describe '.short_without, the handover list of a person' do
    let(:leaver) { member_of(organisation) }
    let(:first_other) { member_of(organisation) }
    let(:second_other) { member_of(organisation) }
    let(:short) { create(:conversation, creator: leaver, title: 'Kurz') }

    before do
      [leaver, first_other].each do |user|
        take_part(user, short)
        take_part(user)
      end
    end

    def listed = described_class.short_without(fresh(leaver)).order(:title).map(&:title)

    it 'lists a conversation with one other person who reads it' do
      expect(listed).to include('Kurz')
    end

    it 'leaves out a conversation in which two others read it' do
      take_part(second_other)

      expect(listed).to eq(['Kurz'])
    end

    it 'lists it again once one of the two others is deactivated' do
      take_part(second_other)
      expect(listed).to eq(['Kurz'])

      membership_of(second_other).update!(active: false)

      expect(listed).to eq(['Kurz', conversation.title].sort)
    end

    it 'counts nobody whose account was erased' do
      take_part(second_other)
      expect(listed).to eq(['Kurz'])

      second_other.update_column(:deleted_at, Time.current)

      expect(listed).to eq(['Kurz', conversation.title].sort)
    end

    it 'counts nobody an invitation that runs is still for' do
      invitation = create(:invitation, organisation: organisation, email: 'neu@example.com', sent_at: 1.hour.ago,
                                       conversation_only: true, inviter: leaver)
      create(:conversation_invitation, conversation: conversation, invitation: invitation, sent_at: 1.hour.ago,
                                       added_by: leaver)

      expect(listed).to eq(['Kurz', conversation.title].sort)
    end

    it 'lists a conversation whose mark is set as without it: the mark decides nothing' do
      expect(listed).to eq(['Kurz', conversation.title].sort)

      conversation.update_column(:frozen_at, Time.current)

      expect(listed).to eq(['Kurz', conversation.title].sort)
    end

    it 'lists a conversation the person archived: their archive is not asked' do
      ConversationParticipant.find_by!(conversation_id: short.id, user_id: leaver.id).update!(archived_at: Time.current)

      expect(listed).to include('Kurz')
    end

    it 'only narrows: behind the read rule it keeps a conversation the person does not read out' do
      expect(described_class.short_without(fresh(first_other)).map(&:title)).to include('Kurz')
      foreign = create(:conversation, creator: second_other, title: 'Fremd')
      take_part(second_other, foreign)

      person = fresh(leaver)
      expect(described_class.short_without(person).map(&:title)).to include('Fremd')
      expect(described_class.visible_to(person).short_without(person).map(&:title)).to include('Kurz')
      expect(described_class.visible_to(person).short_without(person).map(&:title)).not_to include('Fremd')
    end
  end

  # One owner of what a message meets: the page draws the notice and locks the field by
  # it, the token API names it, the sweep asks it under the lock. Each "alone" stands
  # beside the same conversation being open a moment before, so it cannot come from
  # broken test data; and the actor's own question answers the same in every case.
  describe '#state_for, the one owner of the state' do
    let(:writer) { member_of(organisation) }
    let(:other) { member_of(organisation) }

    before do
      take_part(writer)
      take_part(other)
    end

    def state(user = writer)
      fresh_conversation = described_class.find(conversation.id)
      answer = fresh_conversation.state_for(fresh(user))
      # The actor's own question answers the same, in every case.
      somebody_else = fresh_conversation.somebody_else_for?(fresh(user))
      expect(somebody_else).to eq(answer == Conversation::STATE_OPEN)
      expect([Conversation::STATE_OPEN, Conversation::STATE_ALONE]).to include(answer)
      expect(fresh_conversation.alone_for?(fresh(user))).to eq(answer == Conversation::STATE_ALONE)
      answer
    end

    def invite(email, sent_at: 1.hour.ago)
      invitation = create(:invitation, organisation: organisation, email: email, sent_at: sent_at,
                                       conversation_only: true, inviter: writer)
      create(:conversation_invitation, conversation: conversation, invitation: invitation, sent_at: sent_at,
                                       added_by: writer)
    end

    it 'is open while somebody else reads it' do
      expect(state).to eq('open')
      expect(state(other)).to eq('open')
    end

    it 'is alone once the other one is deactivated, and open again when they are back' do
      expect(state).to eq('open')

      membership_of(other).update!(active: false)
      expect(state).to eq('alone')

      membership_of(other).update!(active: true)
      expect(state).to eq('open')
    end

    it 'is alone once the other one left' do
      expect(state).to eq('open')

      ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: other.id).destroy!

      expect(state).to eq('alone')
    end

    it 'is open while an invitation into it runs, and alone once its period here ended' do
      membership_of(other).update!(active: false)
      row = invite('neu@example.com')
      expect(state).to eq('open')

      row.update_column(:sent_at, (Invitation::VALIDITY + 1.minute).ago)
      row.invitation.update_column(:sent_at, (Invitation::VALIDITY + 1.minute).ago)

      expect(state).to eq('alone')
    end

    # Whoever accepted it joined, and left again within its period: its row stays.
    it 'counts no invitation that was accepted' do
      membership_of(other).update!(active: false)
      row = invite('neu@example.com')
      expect(state).to eq('open')

      row.invitation.update_column(:accepted_at, 10.minutes.ago)

      expect(state).to eq('alone')
    end

    # Nobody can tell whose address an invitation names; one to the address the writer
    # signs in with is accepted by the writer's account alone.
    it 'counts no invitation to the address the person signs in with' do
      membership_of(other).update!(active: false)
      invite(writer.email.upcase)
      expect(state).to eq('alone')

      # The same invitation is somebody else for the other participant.
      membership_of(other).update!(active: true)
      membership_of(writer).update!(active: false)
      expect(state(other)).to eq('open')
    end

    # A contact address is a text the person typed: whoever accepts an invitation to it
    # makes an account of their own.
    it 'counts an invitation to the contact address as somebody else' do
      writer.update!(email_visibility: 'contact', contact_email: 'team@example.com')
      membership_of(other).update!(active: false)
      expect(state).to eq('alone')

      invite('team@example.com')

      expect(state).to eq('open')
    end

    it 'answers open or alone with the mark set, as without it: the mark decides nothing' do
      expect(state).to eq('open')

      conversation.update_column(:frozen_at, Time.current)

      expect(state).to eq('open')
      membership_of(other).update!(active: false)
      expect(state).to eq('alone')
      membership_of(other).update!(active: true)
      expect(state).to eq('open')
    end
  end

  # The proposal the notice above the reply field draws and the actor decides
  # under its lock: the open one, while the reader is alone and it stands.
  describe '#successor_proposal_for' do
    let(:writer) { member_of(organisation) }
    let(:other) { member_of(organisation) }
    let(:candidate) { member_of(organisation) }
    let(:proposer) { member_of(organisation) }

    before do
      take_part(writer)
      take_part(other)
      membership_of(other).update!(active: false)
    end

    def propose(decision: nil)
      ConversationSuccessorProposal.create!(conversation: conversation, organisation: organisation, candidate: candidate,
                                            proposed_by: proposer, decision: decision,
                                            decided_by: decision && writer, decided_at: decision && Time.current)
    end

    def proposal_for(user = writer, **) = described_class.find(conversation.id).successor_proposal_for(fresh(user), **)

    it 'answers the open proposal while the reader is alone, with its candidate and proposer' do
      open = propose
      found = proposal_for

      expect(found).to eq(open)
      expect(found.association(:candidate)).to be_loaded
      expect(found.association(:proposed_by)).to be_loaded
    end

    it 'answers nothing while somebody else reads it, and asks nothing when the caller says so' do
      propose
      expect(proposal_for).to be_present

      membership_of(other).update!(active: true)
      expect(proposal_for).to be_nil
      expect(proposal_for(alone: true)).to be_present
      expect(proposal_for(alone: false)).to be_nil
    end

    it 'answers the proposal with the mark set as without it, and nothing for somebody who takes no part' do
      open = propose
      expect(proposal_for).to eq(open)
      expect(proposal_for(candidate)).to be_nil

      conversation.update_columns(frozen_at: Time.current)
      expect(proposal_for).to eq(open)
      expect(proposal_for(candidate)).to be_nil
    end

    it 'leaves a decided proposal out' do
      propose(decision: 'declined')
      expect(proposal_for).to be_nil

      open = propose
      expect(proposal_for).to eq(open)
    end

    it 'answers nothing once the proposal no longer stands' do
      propose
      expect(proposal_for).to be_present

      membership_of(candidate).update!(active: false)
      expect(proposal_for).to be_nil
      membership_of(candidate).update!(active: true)
      expect(proposal_for).to be_present

      membership_of(proposer).update!(active: false)
      expect(proposal_for).to be_nil
    end
  end

  # Whom the notice above the reply field and the mail name: only somebody whose
  # leaving left the reader alone. A deactivation and the end of an invitation's
  # period write no entry, so an older departure is named only where neither can
  # have kept the reader company after it. In doubt, nobody.
  describe '#departure_that_left_alone' do
    include ActiveSupport::Testing::TimeHelpers

    let(:reader) { member_of(organisation) }
    let(:leaver) { member_of(organisation) }

    before do
      take_part(reader)
      take_part(leaver)
    end

    def leave(user = leaver)
      ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: user.id).destroy!
      create(:conversation_post, :system, conversation: conversation, user: user, subject_user: user,
                                          system_event: ConversationParticipationRelease::SYSTEM_EVENT)
    end

    def invite(email, sent_at:)
      invitation = create(:invitation, organisation: organisation, email: email, sent_at: sent_at,
                                       conversation_only: true, inviter: reader)
      create(:conversation_invitation, conversation: conversation, invitation: invitation, sent_at: sent_at,
                                       added_by: reader)
    end

    def named = described_class.find(conversation.id).departure_that_left_alone(fresh(reader))

    it 'names who left when that left the reader alone' do
      entry = leave

      expect(named).to eq(entry)
    end

    it 'names nobody while another row stands beside, a deactivated member\'s' do
      stayer = member_of(organisation)
      take_part(stayer)
      leave
      membership_of(stayer).update!(active: false)

      expect(named).to be_nil
    end

    it 'names nobody once an invitation that ran after the departure ended' do
      invite('neu@example.com', sent_at: 1.hour.ago)
      leave

      travel(Invitation::VALIDITY) { expect(named).to be_nil }
    end

    it 'names nobody once an invitation sent after the departure ended' do
      leave
      travel(1.hour) { invite('neu@example.com', sent_at: Time.current) }

      travel(Invitation::VALIDITY + 2.hours) { expect(named).to be_nil }
    end

    # Its period here ran at the departure and ended later; the invitation was then
    # sent for another conversation and accepted there.
    it 'names nobody where the invitation was accepted elsewhere after the departure' do
      link = invite('neu@example.com', sent_at: 1.hour.ago)
      leave
      take_part(reader, second_conversation)

      travel(Invitation::VALIDITY + 1.hour) do
        create(:conversation_invitation, conversation: second_conversation, invitation: link.invitation, sent_at: Time.current,
                                         added_by: reader)
        link.invitation.update_columns(sent_at: Time.current, accepted_at: Time.current)

        expect(described_class.find(conversation.id).state_for(fresh(reader))).to eq(described_class::STATE_ALONE)
        expect(named).to be_nil
      end
    end

    it 'names who left after an invitation whose period ended before' do
      invite('neu@example.com', sent_at: (Invitation::VALIDITY + 1.hour).ago)
      entry = leave

      expect(named).to eq(entry)
    end

    it 'counts neither an invitation accepted before the departure nor one to the address the reader signs in with' do
      invite('neu@example.com', sent_at: 1.hour.ago).invitation.update_column(:accepted_at, 30.minutes.ago)
      invite(reader.email.upcase, sent_at: 1.hour.ago)
      entry = leave

      expect(named).to eq(entry)
    end

    # An account that was added and then erased: Conversations::AloneSweepJob ends its
    # row without an entry, and the newest change of the people is somebody joining.
    it 'names nobody when the newest change of the people is somebody joining' do
      leave
      create(:conversation_post, :system, conversation: conversation, user: reader, subject_user: member_of(organisation),
                                          system_event: Actors::AddConversationParticipant::SYSTEM_EVENT)

      expect(named).to be_nil
    end
  end

  describe 'ConversationPost.visible_to' do
    it 'lists the posts of the conversations the person reads, and no other' do
      participant = member_of(organisation)
      admin = member_of(organisation, role: role_in(organisation, title: Role::ACCOUNT_ADMIN_TITLE))
      take_part(participant)
      take_part(admin, second_conversation)
      post = create(:conversation_post, conversation: conversation, user: creator)
      elsewhere = create(:conversation_post, conversation: second_conversation, user: creator)

      expect(ConversationPost.visible_to(participant)).to contain_exactly(post)
      expect(ConversationPost.visible_to(admin)).to contain_exactly(elsewhere)
      expect(ConversationPost.visible_to(member_of(organisation))).to be_empty
      expect(ConversationPost.visible_to(nil)).to be_empty

      membership_of(participant).update!(active: false)

      expect(ConversationPost.visible_to(fresh(participant))).to be_empty
      expect(ConversationPost.visible_to(fresh(admin))).to contain_exactly(elsewhere)
    end
  end

  describe 'the tenant' do
    it 'raises on a read without a tenant' do
      conversation
      ActsAsTenant.current_tenant = nil

      expect { described_class.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
      expect { described_class.visible_to(creator).to_a }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
      expect { conversation.visible_to?(creator) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
      expect { conversation.visible_participants.to_a }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    end

    it 'does not find a conversation of another organisation' do
      foreign = ActsAsTenant.with_tenant(other_organisation) do
        create(:conversation, creator: member_of(other_organisation))
      end

      expect(ActsAsTenant.with_tenant(other_organisation) { described_class.exists?(foreign.id) }).to be(true)
      expect(described_class.where(id: foreign.id)).to be_empty
      expect(foreign.visible_to?(creator)).to be(false)
    end
  end

  describe 'the project, a label inside the same organisation' do
    let(:project) { create(:project, organisation: organisation) }
    let(:foreign_project) do
      ActsAsTenant.with_tenant(other_organisation) { create(:project, organisation: other_organisation) }
    end

    it 'takes a project of its own organisation, and none' do
      expect(create(:conversation, creator: creator, project: project).project).to eq(project)
      expect(create(:conversation, creator: creator, project: nil)).to be_persisted
    end

    it 'checks an unsaved project before autosave, without a tenant' do
      author = creator

      ActsAsTenant.without_tenant do
        own = Project.new(organisation: organisation, name: 'Own draft')
        foreign = Project.new(organisation: other_organisation, name: 'Foreign draft')
        fine = described_class.new(organisation: organisation, creator: author, project: own)
        record = described_class.new(organisation: organisation, creator: author, project: foreign)

        fine.save!
        expect(fine.reload.project_id).to eq(own.id)
        expect(own.reload.organisation_id).to eq(organisation.id)
        expect(record.project_id).to be_nil
        expect(record).not_to be_valid
        expect(record.errors.added?(:project, :invalid)).to be(true)
        expect { record.save! }.to raise_error(ActiveRecord::RecordInvalid)
        expect(foreign).to be_new_record
      end
    end

    it 'checks a changed project id even when an unsaved project was assigned before it' do
      own_id = project.id
      foreign_id = foreign_project.id
      author = creator

      ActsAsTenant.without_tenant do
        draft = Project.new(organisation: organisation, name: 'Unused draft')
        record = described_class.new(organisation: organisation, creator: author, project: draft)
        record.project_id = foreign_id

        expect(record).not_to be_valid
        expect(record.errors.added?(:project, :invalid)).to be(true)
        expect { record.save! }.to raise_error(ActiveRecord::RecordInvalid)

        record.update!(project_id: own_id)
        expect(record.reload.project_id).to eq(own_id)
        expect(draft).to be_new_record
      end
    end

    # Twice over: the tenant check of a reference declared before acts_as_tenant, and
    # the model's own check, which also holds where no tenant is set.
    it 'refuses a project of another organisation under its own tenant' do
      record = build(:conversation, creator: creator, project_id: foreign_project.id)

      expect(record).not_to be_valid
      expect(record.errors[:project_id]).to include('association is invalid [ActsAsTenant]')
      expect(record.errors.added?(:project, :invalid)).to be(true)
      expect { record.save! }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'refuses it as well when no tenant is set' do
      ActsAsTenant.without_tenant do
        fine = described_class.new(organisation: organisation, creator: creator, project_id: project.id)
        record = described_class.new(organisation: organisation, creator: creator, project_id: foreign_project.id)

        expect(fine).to be_valid
        expect(record).not_to be_valid
        expect(record.errors.added?(:project, :invalid)).to be(true)
      end
    end

    it 'refuses it as well under the other tenant, which stamps the row as its own' do
      own_project_id = project.id
      expect(project.organisation_id).to eq(organisation.id)

      ActsAsTenant.with_tenant(other_organisation) do
        record = build(:conversation, creator: creator, project_id: own_project_id)

        expect(record).not_to be_valid
        expect(record.organisation_id).to eq(other_organisation.id)
        expect(record.errors.added?(:project, :invalid)).to be(true)
      end
    end

    it 'refuses it as well on a conversation that exists, and takes a project of its own there' do
      existing = create(:conversation, creator: creator)

      expect(existing.update(project_id: foreign_project.id)).to be(false)
      expect(existing.errors.added?(:project, :invalid)).to be(true)
      expect(existing.reload.project_id).to be_nil
      expect(existing.update(project: project)).to be(true)
    end

    it 'keeps the conversation and empties the label when the project row is deleted' do
      labelled = create(:conversation, creator: creator, project: project)

      Project.where(id: project.id).delete_all

      expect(labelled.reload.project_id).to be_nil
    end
  end

  describe 'title and clock' do
    it 'needs no title and stores a blank one as nil' do
      expect(create(:conversation, creator: creator, title: nil).title).to be_nil
      expect(create(:conversation, creator: creator, title: "  \n ").reload.title).to be_nil
      expect(create(:conversation, creator: creator, title: '  Angebot  ').reload.title).to eq('Angebot')
    end

    it 'takes a title of 255 characters and refuses one more' do
      expect(build(:conversation, creator: creator, title: 'a' * 255)).to be_valid

      record = build(:conversation, creator: creator, title: 'a' * 256)
      expect(record).not_to be_valid
      expect(record.errors.added?(:title, :too_long, count: 255)).to be(true)
    end

    it 'holds the length in the database too, past the validations' do
      conversation

      expect { described_class.where(id: conversation.id).update_all(title: 'a' * 256) }
        .to raise_error(ActiveRecord::ValueTooLong)
    end

    it 'sets last_post_at on create when none is given, and keeps a given one' do
      given = 3.days.ago.change(usec: 0)

      expect(create(:conversation, creator: creator).last_post_at).to be_within(5.seconds).of(Time.current)
      expect(create(:conversation, creator: creator, last_post_at: given).reload.last_post_at).to eq(given)
    end

    it 'refuses a row without last_post_at at the database' do
      conversation

      expect { described_class.where(id: conversation.id).update_all(last_post_at: nil) }
        .to raise_error(ActiveRecord::NotNullViolation)
    end

    it 'refuses a row without a creator at the database' do
      conversation

      expect { described_class.where(id: conversation.id).update_all(creator_id: nil) }
        .to raise_error(ActiveRecord::NotNullViolation)
    end
  end

  describe 'deleting a conversation' do
    let(:participant) { member_of(organisation) }
    let!(:row) { take_part(participant) }
    let!(:message) { create(:conversation_post, conversation: conversation, user: participant) }

    def rich_texts
      ActionText::RichText.where(record_type: 'ConversationPost', record_id: message.id)
    end

    it 'takes participants, posts and the rich text of the posts with it through the model' do
      expect(rich_texts.count).to eq(1)

      conversation.destroy!

      expect(ConversationParticipant.where(id: row.id)).to be_empty
      expect(ConversationPost.where(id: message.id)).to be_empty
      expect(rich_texts.count).to eq(0)
    end

    # The reason for dependent: :destroy. The cascade of the database removes the rows
    # and knows nothing of the rich text record.
    it 'takes participants and posts with it at the database, and leaves the rich text behind there' do
      described_class.where(id: conversation.id).delete_all

      expect(ConversationParticipant.where(id: row.id)).to be_empty
      expect(ConversationPost.where(id: message.id)).to be_empty
      expect(rich_texts.count).to eq(1)
    end
  end

  describe 'deleting a conversation with a proposed successor' do
    let(:proposal) do
      create(:conversation_successor_proposal, conversation: conversation, candidate: member_of(organisation),
                                               proposed_by: member_of(organisation))
    end

    it 'takes the proposal with it through the model' do
      proposal
      conversation.destroy!

      expect(ConversationSuccessorProposal.where(id: proposal.id)).to be_empty
    end

    it 'takes the proposal with it at the database' do
      proposal
      described_class.where(id: conversation.id).delete_all

      expect(ConversationSuccessorProposal.where(id: proposal.id)).to be_empty
    end
  end

  # The one way to delete a conversation is its destroy. Each row of what it takes
  # stands beside what it keeps: the same kind of row of a neighbouring conversation
  # with the same people, counted before and after.
  describe 'what a delete takes and what it keeps' do
    let(:project) { create(:project, organisation: organisation) }
    let(:participant) { member_of(organisation) }
    let(:guest) { member_of(organisation, role: Role.guest_for(organisation)) }
    let(:doomed) { create(:conversation, creator: creator, project: project, title: 'Angebot') }
    let(:neighbour) { create(:conversation, creator: creator, project: project, title: 'Rechnung') }

    before do
      [doomed, neighbour].each do |each_conversation|
        [creator, participant, guest].each { |person| take_part(person, each_conversation) }
      end
    end

    def file_blob
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new("\x89PNG\r\n\x1a\n#{'x' * 64}"), filename: 'plan.png',
                                             content_type: 'image/png')
    end

    # A message with a file in its text and a kept translation. No writer of the
    # application puts a file into a message (it is stored as escaped plain text);
    # the rich text could hold one all the same.
    def message_in(in_conversation)
      text = %(<div>Anbei</div><action-text-attachment sgid="#{file_blob.attachable_sgid}"></action-text-attachment>)
      create(:conversation_post, conversation: in_conversation, user: participant, body: text).tap do |post|
        post.keep_translation!(language: 'en', text: 'Attached')
      end
    end

    def rich_texts_of(posts)
      ActionText::RichText.where(record_type: 'ConversationPost', record_id: posts.map(&:id))
    end

    def files_of(rich_text_ids)
      ActiveStorage::Attachment.where(record_type: 'ActionText::RichText', record_id: rich_text_ids)
    end

    def mute(person, in_conversation)
      NotificationSubscription.create!(user: person, subscribable: in_conversation, organisation: organisation,
                                       mode: 'mute', source: NotificationSubscription::SOURCE_SELF)
    end

    def guest_invitation(**attributes)
      create(:invitation, organisation: organisation, conversation_only: true, role: Role.guest_for(organisation),
                          **attributes)
    end

    def link(invitation, in_conversation)
      create(:conversation_invitation, conversation: in_conversation, invitation: invitation)
    end

    # A row as the notifier (in_app) or the mail job (email) writes it: no project, ids only.
    def row_about(in_conversation, recipient, channel: 'in_app')
      Notification.create!(
        organisation: organisation, recipient: recipient, actor: creator, notifiable: in_conversation, project: nil,
        event_type: 'conversation_posted', channel: channel, priority: 'normal', score: 30, state: 'queued',
        group_count: 1, first_event_at: Time.current, happened_at: Time.current, last_event_at: Time.current,
        payload: { 'actor_ids' => [creator.id] }, group_key: "conversation:#{in_conversation.id}",
        dedupe_fingerprint: SecureRandom.hex(16)
      )
    end

    def mailed(row)
      row.tap { create(:email_log, organisation: organisation, notification: row) }
    end

    # One rich text per message; the files of the rich texts are counted apart.
    def delete_doomed
      Prosopite.pause { doomed.destroy! }
    end

    it 'takes the messages, their rich text, its files and the kept translations, and keeps the neighbour’s' do
      gone = [message_in(doomed), create(:conversation_post, conversation: doomed, user: creator)]
      kept = [message_in(neighbour), create(:conversation_post, conversation: neighbour, user: creator)]
      gone_texts = rich_texts_of(gone).ids
      kept_texts = rich_texts_of(kept).ids
      expect([gone_texts.size, kept_texts.size]).to eq([2, 2])
      expect(files_of(gone_texts + kept_texts).group(:record_id).count.values).to eq([1, 1])
      expect(ConversationPost.find(gone.first.id).translations).to eq('en' => 'Attached')

      delete_doomed

      expect(ConversationPost.where(id: gone.map(&:id))).to be_empty
      expect(ActionText::RichText.where(id: gone_texts)).to be_empty
      expect(files_of(gone_texts)).to be_empty
      expect(ConversationPost.where(id: kept.map(&:id)).count).to eq(2)
      expect(ActionText::RichText.where(id: kept_texts).count).to eq(2)
      expect(files_of(kept_texts).count).to eq(1)
      expect(ConversationPost.find(kept.first.id).translations).to eq('en' => 'Attached')
    end

    it 'takes the participant rows, and keeps the neighbour’s' do
      expect(ConversationParticipant.where(conversation_id: [doomed.id, neighbour.id]).count).to eq(6)

      delete_doomed

      expect(ConversationParticipant.where(conversation_id: doomed.id)).to be_empty
      expect(ConversationParticipant.where(conversation_id: neighbour.id).pluck(:user_id))
        .to contain_exactly(creator.id, participant.id, guest.id)
    end

    it 'takes the mutes, and keeps the neighbour’s' do
      gone = mute(participant, doomed)
      kept = mute(participant, neighbour)

      delete_doomed

      expect(NotificationSubscription.where(id: gone.id)).to be_empty
      expect(NotificationSubscription.where(id: kept.id)).to exist
    end

    it 'takes the proposed successors, and keeps the neighbour’s' do
      gone = create(:conversation_successor_proposal, conversation: doomed)
      kept = create(:conversation_successor_proposal, conversation: neighbour)

      delete_doomed

      expect(ConversationSuccessorProposal.where(id: gone.id)).to be_empty
      expect(ConversationSuccessorProposal.where(id: kept.id)).to exist
    end

    it 'takes an open invitation sent for it alone, and keeps one another conversation holds and an accepted one' do
      alone = guest_invitation(email: 'nur-hier@example.com')
      shared = guest_invitation(email: 'auch-dort@example.com')
      accepted = guest_invitation(email: 'schon-da@example.com', accepted_at: 1.hour.ago)
      elsewhere = guest_invitation(email: 'nur-dort@example.com')
      link(alone, doomed)
      link(shared, doomed)
      kept_link = link(shared, neighbour)
      link(accepted, doomed)
      link(elsewhere, neighbour)
      expect(ConversationInvitation.where(conversation_id: doomed.id).count).to eq(3)

      delete_doomed

      expect(ConversationInvitation.where(conversation_id: doomed.id)).to be_empty
      expect(Invitation.where(id: alone.id)).to be_empty
      expect(Invitation.where(id: [shared.id, accepted.id, elsewhere.id]).count).to eq(3)
      expect(ConversationInvitation.where(conversation_id: neighbour.id).pluck(:id, :invitation_id))
        .to contain_exactly([kept_link.id, shared.id], [anything, elsewhere.id])
    end

    it 'takes the inbox rows about it, and keeps an e-mail row with its log and the neighbour’s rows' do
      gone = [row_about(doomed, participant), row_about(doomed, guest), row_about(doomed, guest, channel: 'email')]
      kept_mail = mailed(row_about(doomed, participant, channel: 'email'))
      kept = [row_about(neighbour, participant), mailed(row_about(neighbour, guest, channel: 'email'))]

      delete_doomed

      expect(Notification.where(id: gone.map(&:id))).to be_empty
      expect(Notification.where(id: kept_mail.id)).to exist
      expect(EmailLog.where(notification_id: kept_mail.id)).to exist
      expect(Notification.where(id: kept.map(&:id)).count).to eq(2)
    end

    # A mail log written beside the delete would otherwise fail it: the rows are
    # held before the statement that deletes them, in the order every write of a
    # conversation takes its locks.
    it 'holds the rows about it before it deletes them, after the participants and the proposals' do
      row_about(doomed, participant)
      create(:conversation_successor_proposal, conversation: doomed)

      statements = capture_sql { delete_doomed }

      first = lambda { |pattern|
        statements.index { |sql| sql.match?(pattern) } || raise("no statement matches #{pattern.inspect}")
      }
      participants = first.call(/\ADELETE FROM "conversation_participants"/)
      proposals = first.call(/\ADELETE FROM "conversation_successor_proposals"/)
      held = first.call(/\ASELECT "notifications"\."id" FROM "notifications" .*FOR UPDATE\z/)
      deleted = first.call(/\ADELETE FROM "notifications"/)
      expect([participants, proposals, held, deleted]).to eq([participants, proposals, held, deleted].sort)
      expect(participants).to be < held
    end

    it 'keeps the accounts, the memberships, a guest’s too, and the project of the label' do
      people = [creator, participant, guest].map(&:id)
      expect(Membership.where(user_id: people, organisation_id: organisation.id).count).to eq(3)

      delete_doomed

      expect(User.where(id: people).count).to eq(3)
      expect(Membership.where(user_id: people, organisation_id: organisation.id).count).to eq(3)
      expect(Membership.find_by!(user_id: guest.id, organisation_id: organisation.id).role).to be_guest
      expect(Project.where(id: project.id)).to exist
      expect(described_class.where(id: doomed.id)).to be_empty
    end

    it 'keeps everything of a neighbouring conversation with the same people' do
      # Setup, not code under test: the same rows for both conversations.
      Prosopite.pause do
        [doomed, neighbour].each do |each_conversation|
          message_in(each_conversation)
          mute(guest, each_conversation)
          create(:conversation_successor_proposal, conversation: each_conversation)
          link(guest_invitation, each_conversation)
          row_about(each_conversation, participant)
          mailed(row_about(each_conversation, guest, channel: 'email'))
        end
      end
      everything = lambda {
        posts = ConversationPost.where(conversation_id: neighbour.id)
        texts = rich_texts_of(posts).ids
        [neighbour.reload.attributes, posts.order(:position).map(&:attributes), texts.sort, files_of(texts).count,
         ConversationParticipant.where(conversation_id: neighbour.id).order(:id).map(&:attributes),
         NotificationSubscription.where(subscribable: neighbour).order(:id).map(&:attributes),
         ConversationSuccessorProposal.where(conversation_id: neighbour.id).order(:id).map(&:attributes),
         ConversationInvitation.where(conversation_id: neighbour.id).order(:id).map(&:attributes),
         Invitation.where(id: ConversationInvitation.where(conversation_id: neighbour.id).select(:invitation_id))
                   .order(:id).map(&:attributes),
         Notification.where(notifiable: neighbour).order(:id).map(&:attributes),
         EmailLog.where(notification_id: Notification.where(notifiable: neighbour).select(:id)).count]
      }
      untouched = everything.call
      expect(untouched[4].size).to eq(3)

      delete_doomed

      expect(everything.call).to eq(untouched)
    end
  end

  describe 'what the model is not' do
    it 'has no activity trail, no embeddings and no association named posts' do
      expect(described_class.include?(Trackable)).to be(false)
      expect(described_class.reflect_on_association(:fragments)).to be_nil
      expect(described_class.reflect_on_association(:posts)).to be_nil
      expect(described_class.reflect_on_all_associations(:has_many).map(&:name))
        .to contain_exactly(:conversation_participants, :conversation_posts, :conversation_invitations,
                            :notification_subscriptions, :conversation_successor_proposals)
    end

    it 'has no column that archives a conversation for everybody' do
      expect(described_class.column_names).not_to include('archived_at')
    end
  end

  describe 'the factory' do
    it 'builds a valid record, plain and with every trait' do
      expect(build(:conversation)).to be_valid
      expect(create(:conversation, :untitled).title).to be_nil
      expect(create(:conversation, :labelled).project.organisation_id).to eq(organisation.id)
    end
  end
end
