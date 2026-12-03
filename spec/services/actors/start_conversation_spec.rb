# frozen_string_literal: true

require 'rails_helper'

# What: starting a conversation: the conversation, a participant row for the creator
#   and for each recipient, and the first message with its rows.
# Why: who takes part is the right to read, so a participant is only ever an active
#   member of the organisation, looked up, never taken from a raw id; and a project is
#   a label the creator may only name when they can see it.
# How the examples are built: each refusal stands next to the same call getting
#   through, and "nothing written" is counted.
RSpec.describe Actors::StartConversation, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:other_organisation) { create(:organisation, name: 'Süd AG') }
  let(:creator) { member_of(organisation, admin: true) }
  let(:first_reader) { member_of(organisation) }
  let(:second_reader) { member_of(organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:start) { Time.zone.local(2026, 11, 24, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(org, active: true, admin: false)
    user = create(:user)
    ActsAsTenant.with_tenant(org) do
      role = admin ? create(:admin_role, organisation: org) : create(:role, organisation: org)
      create(:membership, user: user, organisation: org, role: role, active: active)
    end
    User.find(user.id)
  end

  def start_conversation(as: creator, **params)
    params = { title: 'Budget Nord GmbH', recipient_ids: [first_reader.id, second_reader.id],
               body: 'Hier ist der Stand.' }.merge(params)
    described_class.call(organisation: organisation, params: params, current_user: as)
  end

  def counts
    { conversations: Conversation.count, participants: ConversationParticipant.count,
      posts: ConversationPost.count, rows: Notification.count }
  end

  it 'writes the conversation, every participant and the first message, and the rows of the others' do
    result = start_conversation

    expect(result).to be_success
    conversation = result.resource
    expect(conversation).to have_attributes(organisation_id: organisation.id, creator_id: creator.id,
                                            title: 'Budget Nord GmbH', project_id: nil)
    participants = conversation.conversation_participants.to_a
    expect(participants.map(&:user_id)).to contain_exactly(creator.id, first_reader.id, second_reader.id)
    expect(participants.find { |row| row.user_id == creator.id }.added_by_id).to be_nil
    expect(participants.reject { |row| row.user_id == creator.id }.map(&:added_by_id)).to all(eq(creator.id))
    post = conversation.conversation_posts.sole
    expect(post).to have_attributes(user_id: creator.id, kind: 'message')
    expect(conversation.last_post_at).to eq(post.created_at)
    expect(Notification.where(notifiable: conversation).pluck(:recipient_id))
      .to contain_exactly(first_reader.id, second_reader.id)
  end

  # The first message is written inside this actor's transaction, so what it
  # registers for after the commit runs when this transaction commits. A
  # broadcast that failed there raised out of the commit: the conversation
  # stood, the form said it did not, and its creator started it a second time.
  # Answered here as production answers an unexpected error.
  it 'answers a started conversation as started when telling the recipients fails' do
    allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)
    allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, row, **options|
      original.call(row, **options).tap do |service|
        allow(service).to receive(:broadcast_creation).and_raise(ActiveRecord::ConnectionNotEstablished, 'queue database away')
      end
    end
    allow(Rails.error).to receive(:report)
    allow(Conversations::LiveSignal).to receive(:call)

    result = start_conversation

    expect(result).to be_success
    expect(result.resource.conversation_posts.count).to eq(1)
    expect(Conversations::LiveSignal).to have_received(:call).with(conversation_id: result.resource.id, position: 1,
                                                                   organisation: result.resource.organisation)
    expect(Rails.error).to have_received(:report).twice
  end

  it 'names a project the creator can see, as a label' do
    result = start_conversation(project_id: project.id)

    expect(result).to be_success
    expect(result.resource.project_id).to eq(project.id)
    expect(Notification.where(notifiable: result.resource).where.not(project_id: nil)).not_to exist
  end

  it 'refuses a project of another organisation and writes nothing' do
    foreign = ActsAsTenant.with_tenant(other_organisation) { create(:project, organisation: other_organisation) }
    expect(start_conversation(project_id: project.id)).to be_success
    before_call = counts

    result = start_conversation(project_id: foreign.id)

    expect(result.code).to eq(:invalid_project)
    expect(result.errors).to eq([I18n.t('services.actors.conversations.invalid_project')])
    expect(counts).to eq(before_call)
  end

  it 'refuses a project the creator cannot see' do
    plain = member_of(organisation)
    expect(Pundit.policy_scope!(creator, Project)).to include(project)
    expect(Pundit.policy_scope!(plain, Project)).not_to include(project)
    before_call = counts

    # To the admin: a member without a project may write to nobody else.
    result = start_conversation(as: plain, project_id: project.id, recipient_ids: [creator.id])

    expect(result.code).to eq(:invalid_project)
    expect(counts).to eq(before_call)
  end

  it 'refuses a conversation without anybody besides the creator' do
    before_call = counts

    expect(start_conversation(recipient_ids: []).code).to eq(:no_recipients)
    expect(start_conversation(recipient_ids: [creator.id]).code).to eq(:no_recipients)
    expect(counts).to eq(before_call)
    expect(start_conversation(recipient_ids: [creator.id, first_reader.id])).to be_success
  end

  it "takes the creator's own id in another spelling for the creator, not for a recipient" do
    before_call = counts

    expect(start_conversation(recipient_ids: [creator.id.upcase]).code).to eq(:no_recipients)
    expect(start_conversation(recipient_ids: [creator.id.delete('-')]).code).to eq(:no_recipients)
    expect(counts).to eq(before_call)

    result = start_conversation(recipient_ids: [creator.id.upcase, first_reader.id.upcase, first_reader.id])

    expect(result).to be_success
    expect(result.resource.conversation_participants.pluck(:user_id)).to contain_exactly(creator.id, first_reader.id)
  end

  it 'refuses an id that is no id' do
    before_call = counts

    expect(start_conversation(recipient_ids: [first_reader.id, 'not-an-id']).code).to eq(:invalid_recipient)
    expect(counts).to eq(before_call)
  end

  it 'refuses a recipient who is no member, and writes nothing' do
    stranger = member_of(other_organisation)
    before_call = counts

    result = start_conversation(recipient_ids: [first_reader.id, stranger.id])

    expect(result.code).to eq(:invalid_recipient)
    expect(result.errors).to eq([I18n.t('services.actors.conversations.invalid_recipient')])
    expect(counts).to eq(before_call)
  end

  it 'refuses a recipient whose membership is not active, and an id that names nobody' do
    inactive = member_of(organisation, active: false)
    before_call = counts

    expect(start_conversation(recipient_ids: [first_reader.id, inactive.id]).code).to eq(:invalid_recipient)
    expect(start_conversation(recipient_ids: [first_reader.id, SecureRandom.uuid]).code).to eq(:invalid_recipient)
    expect(counts).to eq(before_call)
  end

  # Recipients are the people the creator may write to (Conversations::Recipients):
  # the members they may see and the account admins. The id of an active member
  # they may not see refuses like the id of nobody.
  it 'refuses a member the creator may not see, and takes the same member once they share a project' do
    before_call = counts

    hidden = start_conversation(as: first_reader, recipient_ids: [second_reader.id])
    nobody = start_conversation(as: first_reader, recipient_ids: [SecureRandom.uuid])

    expect([hidden.code, hidden.errors]).to eq([:invalid_recipient, [I18n.t('services.actors.conversations.invalid_recipient')]])
    expect([nobody.code, nobody.errors]).to eq([hidden.code, hidden.errors])
    expect(counts).to eq(before_call)

    [first_reader, second_reader].each do |user|
      create(:project_permission, user: user, project: project, tickets_access: 'read_only')
    end
    expect(start_conversation(as: User.find(first_reader.id), recipient_ids: [second_reader.id])).to be_success
  end

  it 'refuses a creator who is no active member before it looks at anybody else' do
    former = member_of(organisation, active: false)
    stranger = member_of(other_organisation)
    expect(start_conversation(as: first_reader, recipient_ids: [creator.id])).to be_success
    before_call = counts

    result = start_conversation(as: former, recipient_ids: [stranger.id])

    expect(result.code).to eq(:forbidden)
    expect(result.errors).to eq([I18n.t('services.actors.conversations.forbidden')])
    expect(counts).to eq(before_call)
  end

  it 'refuses an empty first message and writes nothing' do
    before_call = counts

    result = start_conversation(body: "  \n ")

    expect(result.code).to eq(:blank_body)
    expect(counts).to eq(before_call)
  end

  it 'refuses a title that is too long' do
    before_call = counts

    result = start_conversation(title: 'x' * (Conversation::MAX_TITLE_LENGTH + 1))

    expect(result.code).to eq(:validation_failed)
    expect(counts).to eq(before_call)
  end
end
