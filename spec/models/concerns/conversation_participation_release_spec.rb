# frozen_string_literal: true

require 'rails_helper'

# What:  the end of a membership ends the person's participations in the
#        conversations of that organisation (ConversationParticipationRelease, in
#        Membership and Admin::Membership), on every path that removes a
#        membership row, and a membership that begins ends what an earlier one
#        left behind. Deactivating ends nothing.
# Why:   the participant row is the whole permission to read a conversation. A
#        row that outlives the membership opens the conversation again the day
#        the person is invited back.
# How:   each door by name; the rows, the entries and the signals counted.
RSpec.describe 'ConversationParticipationRelease', :ci_guard, type: :model do
  let(:organisation) { create(:organisation, name: 'Nord GmbH', conversations_enabled: true) }
  let(:other_organisation) { create(:organisation, name: 'Sued GmbH') }
  let(:admin_role) { in_org { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:admin) { member(admin_role) }
  let(:creator) { member(member_role) }
  let(:leaver) { member(member_role) }
  let!(:first) { conversation_with(creator, leaver) }
  let!(:second) { conversation_with(creator, leaver) }
  let!(:without_leaver) { conversation_with(creator, admin) }
  let!(:elsewhere) do
    ActsAsTenant.with_tenant(other_organisation) do
      create(:membership, user: leaver, organisation: other_organisation)
      create(:membership, user: creator, organisation: other_organisation)
      create(:conversation, organisation: other_organisation, creator: creator).tap do |conversation|
        [creator, leaver].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
      end
    end
  end

  before { allow(Conversations::LiveSignal).to receive(:call) }

  after { ActsAsTenant.current_tenant = nil }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def member(role)
    create(:user).tap do |user|
      in_org { create(:membership, user: user, organisation: organisation, role: role, active: true) }
    end
  end

  def conversation_with(*people)
    in_org do
      create(:conversation, organisation: organisation, creator: people.first).tap do |conversation|
        people.each { |user| create(:conversation_participant, conversation: conversation, user: user) }
      end
    end
  end

  # The release reads once per conversation it ends (the lock of the participant
  # row, the invitations linked to the conversation, the position of the entry),
  # and a removal that takes several memberships runs it once per membership: a
  # loop bounded by one person's conversations, the shape of the join of an
  # acceptance (Conversations::JoinByInvitation). Prosopite is paused around that
  # act alone; the setup stays watched, and so does the common case below.
  def releasing(&) = Prosopite.pause(&)

  def membership_of(user, organisation = self.organisation) = Membership.find_by(user_id: user.id, organisation_id: organisation.id)

  def rows_of(user) = ActsAsTenant.without_tenant { ConversationParticipant.where(user_id: user.id).pluck(:conversation_id) }

  def entries = ActsAsTenant.without_tenant { ConversationPost.where(kind: 'system', system_event: 'membership_ended') }

  def entry_facts = entries.order(:conversation_id).pluck(:conversation_id, :user_id, :subject_user_id)

  def expect_released(author: leaver)
    expect(rows_of(leaver)).to contain_exactly(elsewhere.id)
    expect(rows_of(creator)).to include(first.id, second.id)
    expected = [first, second].sort_by(&:id).map { |conversation| [conversation.id, author.id, leaver.id] }
    expect(entry_facts).to eq(expected)
  end

  describe 'every door that removes a membership row' do
    it 'ends the rows on the members page, one entry per conversation, written as the person, never as the admin' do
      # Under the tenant, as the members page runs it.
      removal = RemoveMembershipService.new(membership: membership_of(leaver), admin: User.find(admin.id))
      expect(releasing { in_org { removal.call } }).to be(true), removal.errors.inspect

      expect_released
      expect(entries.where(user_id: admin.id)).to be_empty
    end

    it 'does the same when the operator destroys the membership in the admin backend' do
      releasing { Admin::Membership.find_by(user_id: leaver.id, organisation_id: organisation.id).destroy! }

      expect_released
    end

    it 'does the same when the person erases their own account' do
      releasing { User.find(leaver.id).soft_delete_and_anonymize! }

      expect(rows_of(leaver)).to be_empty
      expect(entries.pluck(:conversation_id)).to contain_exactly(first.id, second.id, elsewhere.id)
      expect(entries.pluck(:user_id).uniq).to eq([leaver.id])
    end

    it 'does the same when the operator erases the account' do
      releasing { Admin::User.find(leaver.id).soft_delete_and_anonymize! }

      expect(rows_of(leaver)).to be_empty
      expect(entries.pluck(:conversation_id)).to contain_exactly(first.id, second.id, elsewhere.id)
      expect(entries.pluck(:user_id).uniq).to eq([leaver.id])
    end

    it "does the same when the operator deletes the person's role" do
      releasing { Admin::Role.find(member_role.id).destroy! }

      expect(membership_of(leaver)).to be_nil
      expect(rows_of(leaver)).to contain_exactly(elsewhere.id)
      expect(entries.where(subject_user_id: leaver.id).pluck(:conversation_id)).to contain_exactly(first.id, second.id)
      expect(entries.pluck(:user_id).uniq).to contain_exactly(leaver.id, creator.id)
    end

    # The account itself goes: an entry names its author, and the author's row is
    # about to be deleted, so its rows end without one. On the base the delete of
    # the account failed on the participant row.
    it 'ends the rows without an entry when the account itself is destroyed' do
      releasing { ActsAsTenant.without_tenant { User.find(leaver.id).destroy! } }

      expect(User.where(id: leaver.id)).not_to exist
      expect(rows_of(leaver)).to be_empty
      expect(entries).to be_empty
    end

    it 'does the same when the operator destroys the account' do
      releasing { Admin::User.find(leaver.id).destroy! }

      expect(User.where(id: leaver.id)).not_to exist
      expect(rows_of(leaver)).to be_empty
      expect(entries).to be_empty
    end

    it 'raises nothing when the organisation itself is destroyed' do
      expect { releasing { in_org { Organisation.find(organisation.id).destroy! } } }.not_to raise_error

      expect(Organisation.where(id: organisation.id)).not_to exist
      expect(rows_of(leaver)).to contain_exactly(elsewhere.id)
    end
  end

  describe 'what goes with the row' do
    it 'folds the read mark into the conversation' do
      posts = Prosopite.pause do
        in_org { Array.new(3) { |i| create(:conversation_post, conversation: first, user: creator, body: "Nr. #{i}") } }
      end
      in_org { ConversationParticipant.find_by!(conversation_id: first.id, user_id: leaver.id).update!(last_read_position: posts[1].position) }

      releasing { membership_of(leaver).destroy! }

      expect(in_org { Conversation.find(first.id).read_by_departed_position }).to eq(posts[1].position)
    end

    it 'takes the mute and the mail clock along' do
      in_org do
        Actors::MuteConversation.call(conversation: Conversation.find(first.id), current_user: User.find(leaver.id), muted: true)
        ConversationParticipant.find_by!(conversation_id: first.id, user_id: leaver.id).update!(mail_open_since: Time.current)
      end
      expect(in_org { Conversation.find(first.id).muted_by?(leaver) }).to be(true)

      releasing { membership_of(leaver).destroy! }

      expect(in_org { Conversation.find(first.id).muted_by?(leaver) }).to be(false)
      expect(ActsAsTenant.without_tenant { ConversationParticipant.where(user_id: leaver.id).where.not(mail_open_since: nil) }).to be_empty
    end

    it 'keeps the posts of the person' do
      own = in_org { create(:conversation_post, conversation: first, user: leaver, body: 'Mein Stand.') }

      releasing { membership_of(leaver).destroy! }

      expect(ActsAsTenant.without_tenant { ConversationPost.where(id: own.id).exists? }).to be(true)
    end
  end

  # The order every write of a conversation keeps: an invitation before a conversation, the
  # conversations by id, a link row after its conversation. Deleting an invitation deletes
  # its links, so the invitations are held first (by id) and deleted last, once every
  # conversation of the person is locked and its links are gone. No delete of an invitation
  # comes before the conversations are locked (the end of a participation deletes, after
  # its conversation, an invitation it left with none), and the held ones go after the
  # membership.
  it 'holds the invitations first, locks the conversations by id, and deletes the invitations last' do
    invitation = in_org do
      create(:invitation, organisation: organisation, email: leaver.email, conversation_only: true,
                          sent_at: Time.current).tap do |invited|
        [first, without_leaver].each do |conversation|
          create(:conversation_invitation, conversation: conversation, invitation: invited, sent_at: Time.current)
        end
      end
    end

    statements = releasing { capture_sql { membership_of(leaver).destroy! } }

    held = statements.index { |sql| sql.match?(/\ASELECT "invitations"\."id" FROM "invitations" .* ORDER BY "invitations"\."id" ASC FOR UPDATE\z/) }
    locked = statements.index { |sql| sql.match?(/FROM "conversations" .*FOR NO KEY UPDATE\z/) }
    membership_gone = statements.index { |sql| sql.start_with?('DELETE FROM "memberships"') }
    first_invitation_delete = statements.index { |sql| sql.start_with?('DELETE FROM "invitations"') }
    invitations_gone = statements.rindex { |sql| sql.start_with?('DELETE FROM "invitations"') }
    expect([held, locked, membership_gone, invitations_gone]).to all(be_an(Integer)), statements.join("\n")
    expect(held).to be < locked
    expect(statements[locked]).to include('ORDER BY "conversations"."id" ASC FOR NO KEY UPDATE')
    expect(locked).to be < first_invitation_delete
    expect(locked).to be < membership_gone
    expect(membership_gone).to be < invitations_gone
    expect(in_org { Invitation.where(id: invitation.id) }).not_to exist
    expect(in_org { ConversationInvitation.where(invitation_id: invitation.id) }).not_to exist
  end

  describe 'the live signal' do
    it 'goes out once per entry, after the outermost commit' do
      ActiveRecord::Base.transaction do
        releasing { membership_of(leaver).destroy! }
        expect(Conversations::LiveSignal).not_to have_received(:call)
      end

      entries.each do |entry|
        expect(Conversations::LiveSignal).to have_received(:call)
          .with(conversation_id: entry.conversation_id, position: entry.position, organisation: organisation)
      end
      expect(Conversations::LiveSignal).to have_received(:call).twice
    end

    it 'goes out never when the removal rolls back' do
      ActiveRecord::Base.transaction do
        releasing { membership_of(leaver).destroy! }
        raise ActiveRecord::Rollback
      end

      expect(Conversations::LiveSignal).not_to have_received(:call)
      expect(rows_of(leaver)).to include(first.id, second.id)
    end

    it 'leaves the removal standing when the transport of the signal fails' do
      allow(Conversations::LiveSignal).to receive(:call).and_call_original
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to).and_raise(IOError, 'the cable is down')
      allow(Rails.error).to receive(:report)

      expect { releasing { membership_of(leaver).destroy! } }.not_to raise_error

      expect(membership_of(leaver)).to be_nil
      expect(rows_of(leaver)).to contain_exactly(elsewhere.id)
      expect(Rails.error).to have_received(:report).twice
    end

    it 'rolls the removal back when ending a participation fails' do
      allow(Conversations::EndParticipation).to receive(:call).and_raise(ActiveRecord::StatementInvalid, 'refused')

      expect { releasing { membership_of(leaver).destroy! } }.to raise_error(ActiveRecord::StatementInvalid)

      expect(membership_of(leaver)).to be_present
      expect(rows_of(leaver)).to include(first.id, second.id)
    end
  end

  describe 'deactivating' do
    it 'ends nothing and writes nothing' do
      membership_of(leaver).update!(active: false)

      expect(rows_of(leaver)).to include(first.id, second.id, elsewhere.id)
      expect(ActsAsTenant.without_tenant { ConversationPost.where(kind: 'system').count }).to eq(0)
      expect(Conversations::LiveSignal).not_to have_received(:call)
    end
  end

  describe 'a membership that begins' do
    # A row left by an earlier membership (here: removed without callbacks, as
    # rows were left before this concern existed).
    def leave_row_behind!
      Membership.where(user_id: leaver.id, organisation_id: organisation.id).delete_all
    end

    it 'ends the rows an earlier membership left, with the entry' do
      leave_row_behind!

      releasing { in_org { create(:membership, user: User.find(leaver.id), organisation: organisation, role: member_role) } }

      expect(rows_of(leaver)).to contain_exactly(elsewhere.id)
      expect(entry_facts).to eq([first, second].sort_by(&:id).map { |conversation| [conversation.id, leaver.id, leaver.id] })
      expect(ActsAsTenant.without_tenant { Conversation.visible_to(User.find(leaver.id)).pluck(:id) }).to contain_exactly(elsewhere.id)
    end

    it 'does the same when the operator creates the membership, without a tenant' do
      leave_row_behind!

      releasing do
        Admin::Membership.create!(user_id: leaver.id, organisation_id: organisation.id, role_id: member_role.id, active: true)
      end

      expect(rows_of(leaver)).to contain_exactly(elsewhere.id)
      expect(entries.pluck(:conversation_id)).to contain_exactly(first.id, second.id)
    end

    it 'keeps the rows an acceptance just made, and ends only the old ones' do
      leave_row_behind!
      fresh = conversation_with(creator)
      invitation = in_org do
        create(:invitation, organisation: organisation, email: leaver.email, inviter: creator, role: Role.guest_for(organisation),
                            conversation_only: true, sent_at: 1.hour.ago).tap do |sent|
          create(:conversation_invitation, invitation: sent, conversation: fresh, added_by: creator)
        end
      end

      result = releasing { Actors::AcceptInvitation.new(invitation: invitation, current_user: User.find(leaver.id)).call }

      expect(result).to be_success
      expect(rows_of(leaver)).to contain_exactly(fresh.id, elsewhere.id)
      expect(entries.pluck(:conversation_id)).to contain_exactly(first.id, second.id)
    end

    # Every membership that is created or removed asks; without a conversation
    # of the person in the organisation that is one existence check, nothing
    # more, and Prosopite watches it (two memberships created in one loop).
    it 'asks one existence check and nothing else when the person has no conversation there' do
      newcomers = Array.new(2) { create(:user) }
      statements = []
      collect = lambda do |*, payload|
        statements << payload[:sql] if payload[:sql].match?(/(?:FROM|JOIN|INTO|UPDATE)\s+"conversation/)
      end

      ActiveSupport::Notifications.subscribed(collect, 'sql.active_record') do
        newcomers.each { |newcomer| in_org { create(:membership, user: newcomer, organisation: organisation, role: member_role) } }
      end

      expect(statements.size).to eq(2)
      expect(statements).to all(start_with('SELECT 1 AS one FROM "conversation_participants"'))
      expect(entries).to be_empty
    end

    it 'finds nothing to end for a newcomer' do
      newcomer = create(:user)

      in_org { create(:membership, user: newcomer, organisation: organisation, role: member_role) }

      expect(entries).to be_empty
      expect(Conversations::LiveSignal).not_to have_received(:call)
    end
  end

  describe 'a membership without what it names' do
    it 'raises nothing without its organisation row' do
      membership = membership_of(leaver, other_organisation)
      membership.update_column(:organisation_id, SecureRandom.uuid)

      expect { membership.reload.destroy! }.not_to raise_error
      expect(Membership.where(id: membership.id)).not_to exist
    end

    it 'raises nothing and writes no entry without its account row' do
      membership = in_org { create(:membership, user: create(:user), organisation: organisation, role: member_role) }
      membership.update_column(:user_id, SecureRandom.uuid)

      expect { membership.reload.destroy! }.not_to raise_error
      expect(Membership.where(id: membership.id)).not_to exist
      expect(entries).to be_empty
    end
  end

  it 'runs under the tenant of its organisation, whatever tenant the caller set' do
    invitation = in_org do
      create(:invitation, organisation: organisation, email: leaver.email, conversation_only: true,
                          sent_at: Time.current).tap do |invited|
        create(:conversation_invitation, conversation: without_leaver, invitation: invited, sent_at: Time.current)
      end
    end
    ActsAsTenant.current_tenant = other_organisation

    releasing { membership_of(leaver).destroy! }

    expect(rows_of(leaver)).to contain_exactly(elsewhere.id)
    expect(ActsAsTenant.without_tenant { Invitation.where(id: invitation.id) }).not_to exist
    expect(ActsAsTenant.current_tenant).to eq(other_organisation)
  end
end
