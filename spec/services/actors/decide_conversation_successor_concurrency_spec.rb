# frozen_string_literal: true

require 'rails_helper'

# Agreeing to a successor against two other writes of the same conversation, on
# two real connections with committed data, in both orders. Every write of a
# proposal takes the conversation row first (FOR NO KEY UPDATE), so they run one
# after the other and neither ends in a deadlock:
#
# * against "+ Person" of the same person: one participant row, and the open
#   proposal ends (decided, or deleted by the new participant row);
# * against a second proposal the job writes: the outcome of one of the two
#   orders, never both a newcomer and an open proposal.
#
# The first of the two is held inside its transaction until the example releases
# it; the second is watched in pg_stat_activity, never timed with a sleep.
RSpec.describe Actors::DecideConversationSuccessor, 'against another write', :ci_guard do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:project) { create(:project, organisation: organisation) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:ada) { member(projects: [project]) }
  let(:ben) { member }
  let(:cleo) { member(projects: [project]) }
  let(:dora) { member }
  let(:paula) { member(role: admin_role) }
  let(:conversation) do
    create(:conversation, creator: ada, title: 'Budget Nord GmbH').tap do |created|
      [ada, ben].each { |user| create(:conversation_participant, conversation: created, user: user) }
      membership_of(ben).update_columns(active: false) # Ada is alone
    end
  end
  let!(:proposal) do
    create(:conversation_successor_proposal, conversation: conversation, candidate: cleo, proposed_by: paula)
  end

  def member(role: nil, projects: [])
    create(:user).tap do |user|
      create(:membership, user: user, organisation: organisation, role: role || create(:role, organisation: organisation))
      projects.each { |each| create(:project_permission, user: user, project: each, tickets_access: 'read_write') }
    end
  end

  def membership_of(user) = Membership.find_by!(user_id: user.id, organisation_id: organisation.id)

  def in_thread(name, &)
    Thread.new do
      Thread.current[:conversation_run] = name
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.with_tenant(organisation, &)
      end
    end
  end

  def accept_in_thread
    in_thread(:accept) do
      described_class.call(conversation: Conversation.find(conversation.id), proposal_id: proposal.id, decision: :accept,
                           current_user: User.find(ada.id))
    end
  end

  def add_in_thread
    in_thread(:add) do
      Actors::AddConversationParticipant.call(conversation: Conversation.find(conversation.id), person: User.find(cleo.id),
                                              current_user: User.find(ada.id))
    end
  end

  def propose_in_thread
    in_thread(:propose) do
      row = ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: ada.id)
      ApplicationRecord.transaction { ConversationSuccessions.propose!(row, candidate: User.find(dora.id), proposer: User.find(paula.id)) }
    end
  end

  # Holds the run named `name` after `method` of `target` returned, inside its
  # transaction, until `release` is fed.
  def hold(target, method, name, ready, release)
    allow(target).to receive(method).and_wrap_original do |original, *arguments, **options, &block|
      answer = original.call(*arguments, **options, &block)
      if Thread.current[:conversation_run] == name
        ready << true
        release.pop
      end
      answer
    end
  end

  def waiting_query(timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      query = ActiveRecord::Base.connection.select_value(<<~SQL.squish)
        SELECT query FROM pg_stat_activity
        WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
        LIMIT 1
      SQL
      return query if query
      return nil if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.02
    end
  end

  def cancel_lock_waits
    ActiveRecord::Base.connection.select_values(<<~SQL.squish)
      SELECT pg_cancel_backend(pid) FROM pg_stat_activity
      WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()
    SQL
  end

  def finish(*threads)
    threads.each { |thread| raise 'a run did not end' unless thread.join(20) }
    threads.map(&:value)
  end

  def cleo_rows = ConversationParticipant.where(conversation_id: conversation.id, user_id: cleo.id).count
  def proposals = ConversationSuccessorProposal.where(conversation_id: conversation.id).order(:created_at)

  def expect_conversation_lock_wait
    expect(waiting_query).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)
  end

  describe 'beside "+ Person" of the same person' do
    it 'lets the agreement in first, and refuses the add that waited for it' do
      ready = Queue.new
      release = Queue.new
      hold(Conversations::ReadLeftRow, :call, :accept, ready, release)

      accepting = accept_in_thread
      Timeout.timeout(10) { ready.pop }
      adding = add_in_thread
      expect_conversation_lock_wait

      release << true
      accepted, added = finish(accepting, adding)

      expect(accepted).to be_success
      expect(added.code).to eq(:already_participant)
      expect(cleo_rows).to eq(1)
      expect(proposals.map(&:decision)).to eq(['accepted'])
    ensure
      cancel_lock_waits
      release&.<< true
      [accepting, adding].compact.each { |thread| thread.join(5) || thread.kill }
    end

    it 'lets the add in first, which ends the proposal, and refuses the agreement that waited for it' do
      ready = Queue.new
      release = Queue.new
      hold(Conversations::ReadLeftRow, :call, :add, ready, release)

      adding = add_in_thread
      Timeout.timeout(10) { ready.pop }
      accepting = accept_in_thread
      expect_conversation_lock_wait

      release << true
      added, accepted = finish(adding, accepting)

      expect(added).to be_success
      expect(accepted.code).to eq(:not_alone)
      expect(cleo_rows).to eq(1)
      expect(proposals).to be_empty
      expect(ConversationPost.where(conversation_id: conversation.id, system_event: described_class::SYSTEM_EVENT)).to be_empty
    ensure
      cancel_lock_waits
      release&.<< true
      [adding, accepting].compact.each { |thread| thread.join(5) || thread.kill }
    end
  end

  describe 'beside a second proposal of the job' do
    it 'lets the agreement in first; the job finds the person not alone any more and writes nothing' do
      ready = Queue.new
      release = Queue.new
      hold(Conversations::ReadLeftRow, :call, :accept, ready, release)

      accepting = accept_in_thread
      Timeout.timeout(10) { ready.pop }
      proposing = propose_in_thread
      expect_conversation_lock_wait

      release << true
      accepted, proposed = finish(accepting, proposing)

      expect(accepted).to be_success
      expect(proposed).to be_nil
      expect(cleo_rows).to eq(1)
      expect(proposals.map { |each| [each.candidate_id, each.decision] }).to eq([[cleo.id, 'accepted']])
    ensure
      cancel_lock_waits
      release&.<< true
      [accepting, proposing].compact.each { |thread| thread.join(5) || thread.kill }
    end

    it 'lets the job in first; the agreement finds its proposal replaced and lets nobody in' do
      ready = Queue.new
      release = Queue.new
      hold(ConversationSuccessorProposal, :create!, :propose, ready, release)

      proposing = propose_in_thread
      Timeout.timeout(10) { ready.pop }
      accepting = accept_in_thread
      expect_conversation_lock_wait

      release << true
      proposed, accepted = finish(proposing, accepting)

      expect(proposed&.id).to eq(conversation.id)
      expect(accepted.code).to eq(:proposal_gone)
      expect(cleo_rows).to eq(0)
      expect(proposals.map { |each| [each.candidate_id, each.decision] }).to eq([[dora.id, nil]])
    ensure
      cancel_lock_waits
      release&.<< true
      [proposing, accepting].compact.each { |thread| thread.join(5) || thread.kill }
    end

    # The job itself, not only the rule it calls: each row is written in a
    # transaction of its own, so the conversation stays locked from the lock to
    # the new proposal, and an agreement waits for it.
    it 'holds the conversation in a run of the job until the new proposal is written' do
      organisation.update!(conversations_enabled: true)
      ready = Queue.new
      release = Queue.new
      hold(ConversationSuccessorProposal, :create!, :job, ready, release)

      running = in_thread(:job) { Conversations::SuccessorProposalJob.perform_now(organisation.id, dora.id, paula.id) }
      Timeout.timeout(10) { ready.pop }
      accepting = accept_in_thread
      expect_conversation_lock_wait

      release << true
      accepted = finish(running, accepting).last

      expect(accepted.code).to eq(:proposal_gone)
      expect(cleo_rows).to eq(0)
      expect(proposals.map { |each| [each.candidate_id, each.decision] }).to eq([[dora.id, nil]])
    ensure
      cancel_lock_waits
      release&.<< true
      [running, accepting].compact.each { |thread| thread.join(5) || thread.kill }
    end
  end
end
