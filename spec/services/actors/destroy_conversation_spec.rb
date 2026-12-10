# frozen_string_literal: true

require 'rails_helper'

# What:  deleting a conversation (Actors::DestroyConversation), for everybody in
#        it. The creator deletes while they read it; once the creator is no
#        active member of the organisation any more, every participant who reads
#        it may, a guest too. Nobody else: not a participant beside an active
#        creator, not an account admin who takes no part.
# Why:   a conversation is correspondence between the people in it. Deleting it
#        takes it from all of them, so the rule is the policy's, asked under the
#        lock of the row, and the delete tells nobody: no activity, no job, no
#        mail, no entry in the register of deletions, no signal.
# How:   every refusal counts that nothing went, beside a delete that went. Each
#        "nothing written" stands beside a write of the same kind that is seen.
RSpec.describe Actors::DestroyConversation, :ci_guard, type: :service do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:creator) { member_of }
  let(:reader) { member_of }
  let(:guest) { member_of(role: Role.guest_for(organisation)) }
  let(:admin) { member_of(role: admin_role) }
  let(:conversation) { create(:conversation, creator: creator, title: 'Angebot') }

  before do
    ActsAsTenant.current_tenant = organisation
    [creator, reader, guest].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    write(by: reader, body: 'Das Angebot steht.')
  end

  after { ActsAsTenant.current_tenant = nil }

  def member_of(role: member_role, active: true)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role, active: active)
    User.find(user.id)
  end

  def membership_of(user) = Membership.find_by!(user_id: user.id, organisation_id: organisation.id)

  def write(by:, body: 'Hallo', in_conversation: conversation)
    result = Actors::PostToConversation.call(conversation: Conversation.find(in_conversation.id), params: { body: body },
                                             current_user: User.find(by.id))
    expect(result).to be_success
    result
  end

  def delete(as:, found: Conversation.find(conversation.id))
    Prosopite.pause { described_class.call(conversation: found, current_user: User.find(as.id)) }
  end

  def stored?(id = conversation.id) = Conversation.exists?(id)

  def stored_rows
    [Conversation.where(id: conversation.id).count, ConversationPost.where(conversation_id: conversation.id).count,
     ConversationParticipant.where(conversation_id: conversation.id).count]
  end

  it 'lets the creator delete' do
    expect(stored_rows).to eq([1, 1, 3])

    result = delete(as: creator)

    expect(result).to be_success
    expect(result.resource).to be_nil
    expect(stored_rows).to eq([0, 0, 0])
  end

  it 'refuses a participant while the creator is an active member, and lets the creator delete after it' do
    # The same question for two people, not a read of the code under test.
    Prosopite.pause do
      [reader, guest].each do |person|
        result = delete(as: person)

        expect(result).not_to be_success
        expect(result.code).to eq(:forbidden)
        expect(stored_rows).to eq([1, 1, 3])
      end
    end

    expect(delete(as: creator)).to be_success
    expect(stored?).to be(false)
  end

  {
    'removed from the organisation' => ->(membership) { membership.destroy! },
    'deactivated' => ->(membership) { membership.update!(active: false) }
  }.each do |words, gone|
    context "when the creator is #{words}" do
      before { Prosopite.pause { gone.call(membership_of(creator)) } }

      it 'lets every reader delete, a guest too' do
        expect(described_class.call(conversation: Conversation.find(conversation.id),
                                    current_user: User.find(admin.id))).not_to be_success
        expect(stored?).to be(true)

        expect(delete(as: guest)).to be_success
        expect(stored?).to be(false)
      end

      it 'lets the other reader delete as well' do
        expect(delete(as: reader)).to be_success
        expect(stored?).to be(false)
      end
    end
  end

  it 'refuses an account admin who takes no part, beside the creator who deletes' do
    result = delete(as: admin)

    expect(result).not_to be_success
    expect(result.code).to eq(:forbidden)
    expect(stored_rows).to eq([1, 1, 3])
    expect(delete(as: creator)).to be_success
  end

  # The conversation was found through the read rule, then the participation
  # ended before the lock: the question under the lock answers.
  it 'refuses the creator whose participation ended between the lookup and the lock' do
    found = Conversation.find(conversation.id)
    expect(ConversationPolicy.new(User.find(creator.id), found).destroy?).to be(true)
    ConversationParticipant.where(conversation_id: conversation.id, user_id: creator.id).delete_all

    result = delete(as: creator, found: found)

    expect(result).not_to be_success
    expect(result.code).to eq(:forbidden)
    expect(stored?).to be(true)
  end

  it 'answers a second delete of the same conversation with the refusal, not an unexpected error' do
    found = Conversation.find(conversation.id)
    second = Conversation.find(conversation.id)
    expect(delete(as: creator, found: found)).to be_success

    result = delete(as: creator, found: second)

    expect(result).not_to be_success
    expect(result.code).to eq(:forbidden)
  end

  it 'locks the conversation row before it asks the policy and before anything is deleted' do
    statements = capture_sql { delete(as: creator) }

    first = lambda { |pattern|
      statements.index { |sql| sql.match?(pattern) } || raise("no statement matches #{pattern.inspect}")
    }
    locked = first.call(/\ASELECT .* FROM "conversations" WHERE .*FOR NO KEY UPDATE\z/)
    asked = first.call(/FROM "conversations" WHERE .*"conversation_participants"/)
    deleted = first.call(/\ADELETE FROM /)
    expect([locked, asked, deleted]).to eq([locked, asked, deleted].sort)
    expect(locked).to be < asked
  end

  describe 'what the delete does not write' do
    let(:project) { create(:project, organisation: organisation) }

    def broadcasts
      seen = []
      subscriber = ActiveSupport::Notifications.subscribe('broadcast.action_cable') { |*, payload| seen << payload[:broadcasting] }
      yield
      seen
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    def counts
      [Activity.count, OutboxEvent.count, AttachmentDeletionRecord.count, ActionMailer::Base.deliveries.size]
    end

    def image_blob
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new("\x89PNG\r\n\x1a\n#{'x' * 64}"), filename: 'shot.png',
                                             content_type: 'image/png')
    end

    it 'writes no activity, no outbox event, no entry in the register of deletions and sends no mail' do
      before_delete = counts

      expect(delete(as: creator)).to be_success

      expect(counts).to eq(before_delete)
    end

    # With conversations switched on, so a signal could be sent at all.
    it 'enqueues no job and sends no broadcast', :conversations_on do
      with_test_queue_adapter do
        seen = broadcasts { expect(delete(as: creator)).to be_success }

        expect(enqueued_jobs).to be_empty
        expect(seen).to be_empty
      end
    end

    # The counters above see what they count: a ticket writes an activity and an
    # outbox event, a ticket with an image in its text an entry in the register
    # when it is deleted, a message to a conversation a job and its live signal.
    it 'counts what other writes of the application write', :conversations_on do
      ticket = nil
      expect { Current.set(user: creator) { ticket = create(:ticket, project: project, organisation: organisation, creator: creator) } }
        .to change(Activity, :count).by_at_least(1).and change(OutboxEvent, :count).by_at_least(1)
      pictured = create(:ticket, project: project, organisation: organisation, creator: creator,
                                 content: %(<div>Bild</div><action-text-attachment sgid="#{image_blob.attachable_sgid}"></action-text-attachment>))
      expect { Prosopite.pause { pictured.destroy! } }.to change(AttachmentDeletionRecord, :count).by(1)
      expect(ticket).to be_persisted

      with_test_queue_adapter do
        seen = broadcasts { write(by: creator) }

        expect(enqueued_jobs).not_to be_empty
        expect(seen).not_to be_empty
      end
    end
  end
end
