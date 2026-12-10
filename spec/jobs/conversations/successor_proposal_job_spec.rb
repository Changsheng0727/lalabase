# frozen_string_literal: true

require 'rails_helper'

# What:  Conversations::SuccessorProposalJob, the job an account admin's
#        proposal of a successor enqueues: one proposal per conversation in
#        which somebody reads and is alone, and ONE mail per such person
#        (ConversationMailer#successor_proposed).
# Why:   the admin's request reads no conversation, so its answer tells nothing;
#        this job decides who gets a proposal, and nothing else may.
# How:   the people come and go through the doors the application has; the job
#        runs as the worker runs it, without a tenant, and the mails it enqueues
#        are read from the queue. Prosopite is paused: the job asks every row
#        again under the lock of its conversation, one by one, on purpose.
RSpec.describe Conversations::SuccessorProposalJob, :ci_guard, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:seat_role) { in_org { create(:role, organisation: organisation) } }
  let(:admin_role) { in_org { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) } }
  let(:paula) { member('Paula', 'Admin', role: admin_role) }
  let(:cleo) { member('Cleo', 'Nachfolge') }
  let(:ada) { member('Ada', 'Autorin') }
  let(:ben) { member('Ben', 'Leser') }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    switch_conversations(on: false)
    Prosopite.pause
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def member(first, last, org = organisation, role: nil)
    create(:user, first_name: first, last_name: last).tap do |user|
      in_org(org) do
        create(:membership, user: user, organisation: org, role: role || create(:role, organisation: org), active: true)
      end
    end
  end

  def conversation_with(*people, title: nil, org: organisation)
    in_org(org) do
      create(:conversation, organisation: org, creator: people.first, title: title).tap do |created|
        people.each { |user| create(:conversation_participant, conversation: created, user: user) }
      end
    end
  end

  def membership_of(user, org = organisation) = Membership.find_by!(user_id: user.id, organisation_id: org.id)
  def set_active(user, active, org = organisation) = membership_of(user, org).update_columns(active: active)

  # Somebody who took part and reads nothing any more: their row stays, and
  # the others are alone.
  def alone_in(*people, title:)
    set_active(ben, true)
    conversation_with(*people, ben, title: title).tap { set_active(ben, false) }
  end

  def proposals(conversation)
    ActsAsTenant.without_tenant { ConversationSuccessorProposal.where(conversation_id: conversation.id).order(:created_at).to_a }
  end

  def open_proposal(conversation) = proposals(conversation).find { |proposal| proposal.decision.nil? }

  def invite_into(conversation, sent_at:, by:, email: 'neu@example.com')
    in_org do
      invitation = create(:invitation, organisation: organisation, email: email, conversation_only: true,
                                       sent_at: sent_at, inviter: by)
      create(:conversation_invitation, conversation: conversation, invitation: invitation, sent_at: sent_at, added_by: by)
    end
  end

  def propose_in(conversation, candidate:, proposer: paula, decision: nil)
    ActsAsTenant.without_tenant do
      ConversationSuccessorProposal.create!(conversation: conversation, organisation_id: conversation.organisation_id,
                                            candidate: candidate, proposed_by: proposer, decision: decision)
    end
  end

  # Runs the job as the worker does (no tenant) and returns the params of the
  # mails it enqueued.
  def run_job(candidate: cleo, proposer: paula, org: organisation)
    clear_enqueued_jobs
    ActsAsTenant.current_tenant = nil
    described_class.perform_now(org.id, candidate.id, proposer.id)
    enqueued_jobs.select { |job| job[:job] == ConversationMailer.delivery_job }.map do |job|
      mailer, action, _delivery, arguments = ActiveJob::Arguments.deserialize(job[:args])
      expect([mailer, action]).to eq(%w[ConversationMailer successor_proposed])
      arguments[:params]
    end
  end

  def named(mail) = mail[:conversations].map { |each| each['id'] }

  describe 'which conversations get a proposal' do
    it 'writes one for every conversation in which somebody reads and is alone, and for no other' do
      alone = alone_in(ada, title: 'Allein')
      open = conversation_with(ada, cleo, title: 'Offen')
      waiting = conversation_with(ada, title: 'Wartet')
      invite_into(waiting, sent_at: 1.hour.ago, by: ada)
      # The mark decides nothing: a conversation whose mark is set and that one person
      # reads is found as alone like any other.
      marked = alone_in(ada, title: 'Markiert')
      in_org { Conversation.where(id: marked.id).update_all(frozen_at: Time.current) }
      nils = member('Nils', 'Niemand')
      nobody = conversation_with(nils, title: 'Niemand')
      set_active(nils, false)

      mails = run_job

      [alone, marked].each do |each|
        expect(proposals(each).map { |proposal| [proposal.candidate_id, proposal.proposed_by_id, proposal.decision] })
          .to eq([[cleo.id, paula.id, nil]])
      end
      expect(proposals(alone).sole.organisation_id).to eq(organisation.id)
      expect([open, waiting, nobody].flat_map { |each| proposals(each) }).to be_empty
      expect(mails.map { |mail| mail[:user] }).to eq([ada])
      expect(named(mails.sole)).to contain_exactly(alone.id, marked.id)
    end

    it 'leaves out a conversation in which the candidate has a participant row' do
      own = alone_in(cleo, title: 'Selbst allein')
      other = alone_in(ada, title: 'Andere')

      mails = run_job

      expect(proposals(own)).to be_empty
      expect(proposals(other).map(&:candidate_id)).to eq([cleo.id])
      expect(mails.map { |mail| mail[:user] }).to eq([ada])
    end

    it 'leaves out a conversation whose person declined this candidate before' do
      declined = alone_in(ada, title: 'Abgelehnt')
      declined_row = propose_in(declined, candidate: cleo, decision: ConversationSuccessorProposal::DECLINED)
      other = alone_in(ada, title: 'Andere')

      mail = run_job.sole

      expect(proposals(declined)).to eq([declined_row])
      expect(proposals(other).map(&:candidate_id)).to eq([cleo.id])
      expect(named(mail)).to eq([other.id])
    end

    it 'leaves the open proposal that names this candidate already as it is' do
      kept = alone_in(ada, title: 'Schon')
      other_admin = member('Olga', 'Admin', role: admin_role)
      standing = propose_in(kept, candidate: cleo, proposer: other_admin)
      other = alone_in(ada, title: 'Andere')

      mail = run_job.sole

      expect(proposals(kept).map { |each| [each.id, each.proposed_by_id, each.decision] })
        .to eq([[standing.id, other_admin.id, nil]])
      expect(proposals(other).map(&:candidate_id)).to eq([cleo.id])
      expect(named(mail)).to eq([other.id])
    end

    # An open proposal that does not stand any more (its proposer left) shows
    # nobody anything: a new proposal of the same candidate takes its place and
    # is told, as one of another candidate would be.
    it 'replaces an open proposal of this candidate that does not stand any more' do
      conversation = alone_in(ada, title: 'Verwaist')
      olga = member('Olga', 'Admin', role: admin_role)
      stale = propose_in(conversation, candidate: cleo, proposer: olga)
      set_active(olga, false)
      expect(ActsAsTenant.without_tenant { stale.reload.standing? }).to be(false)

      mail = run_job.sole

      expect(proposals(conversation).map(&:id)).not_to include(stale.id)
      expect(proposals(conversation).map { |each| [each.candidate_id, each.proposed_by_id, each.decision] })
        .to eq([[cleo.id, paula.id, nil]])
      expect(named(mail)).to eq([conversation.id])
    end

    it 'replaces the open proposal of another candidate' do
      conversation = alone_in(ada, title: 'Wechsel')
      dora = member('Dora', 'Erste')
      first = propose_in(conversation, candidate: dora)

      mail = run_job.sole

      expect(proposals(conversation).map(&:id)).not_to include(first.id)
      expect(proposals(conversation).map { |each| [each.candidate_id, each.decision] }).to eq([[cleo.id, nil]])
      expect(named(mail)).to eq([conversation.id])
    end

    it 'keeps a decided proposal of another candidate beside the new one' do
      conversation = alone_in(ada, title: 'Neu')
      dora = member('Dora', 'Erste')
      decided = propose_in(conversation, candidate: dora, decision: ConversationSuccessorProposal::DECLINED)

      run_job

      expect(proposals(conversation).map { |each| [each.id == decided.id, each.candidate_id, each.decision] })
        .to contain_exactly([true, dora.id, 'declined'], [false, cleo.id, nil])
    end
  end

  describe 'what is asked again' do
    let!(:conversation) { alone_in(ada, title: 'Allein') }

    it 'writes for a candidate and a proposer who are valid' do
      expect(run_job.size).to eq(1)
      expect(open_proposal(conversation).candidate_id).to eq(cleo.id)
    end

    {
      'a deactivated candidate' => ->(spec) { spec.set_active(spec.cleo, false) },
      'a candidate whose role takes no seat' => lambda { |spec|
        spec.in_org { spec.membership_of(spec.cleo).update!(role: Role.guest_for(spec.organisation)) }
      },
      'a candidate who is no member' => ->(spec) { spec.in_org { spec.membership_of(spec.cleo).destroy! } },
      'a proposer who is no account admin any more' => lambda { |spec|
        spec.in_org { spec.membership_of(spec.paula).update!(role: spec.seat_role) }
      },
      'a deactivated proposer' => ->(spec) { spec.set_active(spec.paula, false) }
    }.each do |label, change|
      it "writes nothing and mails nobody for #{label}" do
        cleo
        paula
        change.call(self)

        expect(run_job).to be_empty
        expect(proposals(conversation)).to be_empty
      end
    end

    it 'writes nothing for a candidate of another organisation' do
      other = create(:organisation, :conversations_enabled)
      stranger = member('Sven', 'Fremd', other)

      expect(run_job(candidate: stranger)).to be_empty
      expect(proposals(conversation)).to be_empty
    end

    it 'writes nothing for ids that name nobody' do
      clear_enqueued_jobs
      described_class.perform_now(organisation.id, SecureRandom.uuid, paula.id)
      described_class.perform_now(organisation.id, cleo.id, SecureRandom.uuid)
      described_class.perform_now(SecureRandom.uuid, cleo.id, paula.id)

      expect(proposals(conversation)).to be_empty
      expect(enqueued_jobs).to be_empty
    end

    it 'writes nothing where conversations are off, and writes once they are on' do
      organisation.update_columns(conversations_enabled: false)
      expect(run_job).to be_empty
      expect(proposals(conversation)).to be_empty

      switch_conversations(on: true)
      expect(run_job.size).to eq(1)
      expect(proposals(conversation).size).to eq(1)
    end
  end

  describe 'the mail' do
    it 'goes once to each person, naming all their conversations of this run' do
      first = alone_in(ada, title: 'Erste')
      second = alone_in(ada, title: 'Zweite')
      cleos = conversation_with(cleo, title: 'Leer')
      dana = member('Dana', 'Dritte')
      danas = alone_in(dana, title: 'Danas')

      mails = run_job

      expect(mails.map { |mail| mail[:user] }).to contain_exactly(ada, dana)
      ada_mail = mails.find { |mail| mail[:user] == ada }
      expect(named(ada_mail)).to contain_exactly(first.id, second.id)
      expect(ada_mail[:organisation]).to eq(organisation)
      expect(ada_mail[:candidate]).to eq(cleo)
      expect(ada_mail[:proposer]).to eq(paula)
      expect(ada_mail[:conversations].find { |each| each['id'] == first.id })
        .to eq({ 'id' => first.id, 'title' => 'Erste', 'people_ids' => [ben.id] })
      expect(named(mails.find { |mail| mail[:user] == dana })).to eq([danas.id])
      expect(proposals(cleos)).to be_empty
    end

    it 'leaves out the person who said "never", while the proposal stands' do
      conversation = alone_in(ada, title: 'Still')
      User.find(ada.id).notification_settings.store_conversation_mail!(User::NotificationSettings::CONVERSATION_MAIL_NEVER)
      other = alone_in(member('Dana', 'Dritte'), title: 'Laut')

      mails = run_job

      expect(mails.map { |mail| named(mail) }).to eq([[other.id]])
      expect(open_proposal(conversation).candidate_id).to eq(cleo.id)
    end

    it 'leaves out a muted conversation, while its proposal stands' do
      muted = alone_in(ada, title: 'Stumm')
      loud = alone_in(ada, title: 'Laut')
      in_org do
        result = Actors::MuteConversation.call(conversation: Conversation.find(muted.id), current_user: User.find(ada.id),
                                               muted: true)
        raise result.errors.to_s unless result.success?
      end

      mail = run_job.sole

      expect(named(mail)).to eq([loud.id])
      expect(open_proposal(muted).candidate_id).to eq(cleo.id)
    end

    it 'mails nothing when every conversation of the person is muted, while the proposals stand' do
      muted = alone_in(ada, title: 'Stumm')
      in_org do
        Actors::MuteConversation.call(conversation: Conversation.find(muted.id), current_user: User.find(ada.id), muted: true)
      end

      expect(run_job).to be_empty
      expect(open_proposal(muted).candidate_id).to eq(cleo.id)
    end

    it 'mails nobody a second time for a proposal that stands already' do
      alone_in(ada, title: 'Einmal')
      expect(run_job.size).to eq(1)

      expect(run_job).to be_empty
    end
  end

  describe 'the locks' do
    it 'locks the conversation, then the participant row, then the open proposal, and writes after them' do
      conversation = alone_in(ada, title: 'Sperre')
      propose_in(conversation, candidate: member('Dora', 'Erste'))

      statements = capture_sql { run_job }

      locks = statements.grep(/FOR NO KEY UPDATE/)
      conversation_lock = locks.index { |sql| sql.include?('FROM "conversations"') }
      row_lock = locks.index { |sql| sql.include?('FROM "conversation_participants"') }
      proposal_lock = locks.index { |sql| sql.include?('FROM "conversation_successor_proposals"') }
      expect([conversation_lock, row_lock, proposal_lock]).to all(be_an(Integer)), locks.join("\n")
      expect(conversation_lock).to be < row_lock
      expect(row_lock).to be < proposal_lock
      written = statements.index { |sql| sql.start_with?('INSERT INTO "conversation_successor_proposals"') }
      expect(written).to be > statements.index(locks[proposal_lock])
    end

    # The rows only narrow; propose! decides under the lock. A row handed on
    # whose person is not alone any more gets nothing.
    it 'asks whether the person is alone again under the lock' do
      conversation = alone_in(ada, title: 'Wieder da')
      allow(ConversationAloneSpells).to receive(:alone).and_wrap_original do |original, **args|
        original.call(**args).tap { set_active(ben, true) }
      end

      expect(run_job).to be_empty
      expect(proposals(conversation)).to be_empty
    end

    # Alone, but not a reader any more: deactivated between the read of the rows
    # and the lock. Nobody else reads either, so only the second question keeps
    # the job from proposing to somebody who reads nothing.
    it 'asks whether the person still reads again under the lock' do
      conversation = alone_in(ada, title: 'Gegangen')
      allow(ConversationAloneSpells).to receive(:alone).and_wrap_original do |original, **args|
        original.call(**args).tap { set_active(ada, false) }
      end

      expect(run_job).to be_empty
      expect(proposals(conversation)).to be_empty
    end
  end
end
