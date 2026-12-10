# frozen_string_literal: true

require 'rails_helper'

# What:  adding a person to a conversation (Actors::AddConversationParticipant).
#        Whoever reads the conversation may add somebody the form of a new
#        conversation would offer them (Conversations::Recipients: the active
#        members they may see and the active account admins). The newcomer reads
#        everything written so far, starts with nothing unread, and the history
#        says who was added by whom, in ids.
# Why:   the participant list is the whole permission of a conversation. An add
#        that skipped the controller must still not let a stranger in, nor tell a
#        customer of people they may not see.
# How:   every refusal counts that nothing was written; the system entry is read
#        as stored, so a name in it would show.
RSpec.describe Actors::AddConversationParticipant, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:creator) { member_of(projects: [project]) }
  let(:colleague) { member_of(projects: [project]) }
  let(:newcomer) { member_of(projects: [project]) }
  let(:conversation) { create(:conversation, creator: creator, title: 'Budget') }
  let(:start) { Time.zone.local(2026, 12, 8, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [creator, colleague].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(role: member_role, projects: [], active: true)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role, active: active)
    projects.each { |p| create(:project_permission, user: user, project: p, tickets_access: 'read_only') }
    User.find(user.id)
  end

  def add(user, as: creator, at: start + 1.minute)
    travel_to(at)
    described_class.call(conversation: Conversation.find(conversation.id), person: user, current_user: as)
  end

  def message(by:, at:)
    travel_to(at)
    Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Hallo' },
                                    current_user: by).resource
  end

  # A participation that ended with a message unread: the row stays stored
  # (the read rule hides it), the participant row is gone.
  def left_unread_row(user)
    create(:conversation_participant, conversation: conversation, user: user)
    message(by: colleague, at: start + 30.seconds)
    ConversationParticipant.where(conversation_id: conversation.id, user_id: user.id).delete_all
    Notification.find_by!(notifiable: conversation, recipient_id: user.id)
  end

  def participant(user)
    ConversationParticipant.find_by(conversation_id: conversation.id, user_id: user.id)
  end

  def written
    [ConversationParticipant.count, ConversationPost.count]
  end

  it 'adds the person, who reads everything so far and starts with nothing unread' do
    first = message(by: creator, at: start + 1.minute)
    second = message(by: colleague, at: start + 2.minutes)

    result = add(newcomer, at: start + 3.minutes)

    expect(result).to be_success
    entry = ConversationPost.where(conversation_id: conversation.id).in_order.last
    expect(participant(newcomer)).to have_attributes(added_by_id: creator.id, last_read_position: entry.position,
                                                     archived_at: nil)
    expect(Conversation.visible_to(newcomer)).to include(conversation)
    expect(ConversationPost.visible_to(newcomer).where(conversation_id: conversation.id))
      .to include(first, second, entry)
    expect(Notification.where(notifiable: conversation, recipient_id: newcomer.id)).to be_empty
  end

  it 'writes one system entry of ids and no name, and moves the conversation in the list' do
    result = add(newcomer, at: start + 5.minutes)

    entry = ConversationPost.where(conversation_id: conversation.id).sole
    expect(result.resource).to eq(entry)
    expect(entry).to have_attributes(kind: 'system', system_event: 'participant_added', user_id: creator.id,
                                     subject_user_id: newcomer.id, second_user_id: nil, invitation_id: nil)
    expect(ActionText::RichText.where(record: entry)).to be_empty
    stored = entry.attributes.values.map(&:to_s).join(' ')
    names = [newcomer.first_name, newcomer.last_name, newcomer.email, creator.first_name, creator.email].compact_blank
    expect(stored).not_to include(*names)
    expect(Conversation.find(conversation.id).last_post_at).to eq(start + 5.minutes)
  end

  it 'signals the open pages after the commit with the position of the entry' do
    allow(Conversations::LiveSignal).to receive(:call)

    add(newcomer)

    entry = ConversationPost.where(conversation_id: conversation.id).sole
    expect(Conversations::LiveSignal).to have_received(:call)
      .with(conversation_id: conversation.id, position: entry.position, organisation: organisation)
  end

  it 'marks a row left from an earlier participation as read, and the next message brings it back' do
    old_row = left_unread_row(newcomer)

    expect(add(newcomer)).to be_success
    expect(old_row.reload).to be_state_read

    message(by: colleague, at: start + 2.minutes)
    expect(old_row.reload).to be_unread
  end

  it 'leaves a row archived in an earlier participation archived, and the next message brings it back alone' do
    old_row = left_unread_row(newcomer)
    old_row.archive!

    expect(add(newcomer)).to be_success
    expect(old_row.reload).to be_state_archived

    later = message(by: colleague, at: start + 2.minutes)
    expect(old_row.reload).to have_attributes(state: 'queued', group_count: 1)
    expect(old_row.payload['post_ids']).to eq([later.id])
  end

  it 'lets a customer without a project add an account admin, and nobody they may not see' do
    customer = member_of
    admin = member_of(role: admin_role)
    create(:conversation_participant, conversation: conversation, user: customer)

    hidden = newcomer
    before_count = written
    refused = add(hidden, as: customer)
    expect(refused).not_to be_success
    expect(refused.code).to eq(:invalid_recipient)
    expect(written).to eq(before_count)

    expect(add(admin, as: customer)).to be_success
    expect(participant(admin)).to be_present
  end

  it 'adds a person to a conversation whose mark is set, as without it, and leaves the mark' do
    conversation.update_columns(frozen_at: start)

    expect { expect(add(newcomer)).to be_success }.to change(ConversationPost, :count).by(1)
    expect(ConversationParticipant.where(conversation_id: conversation.id, user_id: newcomer.id)).to exist
    expect(Conversation.find(conversation.id).frozen_at).to eq(start)
  end

  it 'refuses a person who already takes part, and writes nothing' do
    before_count = written

    result = add(colleague)

    expect(result.code).to eq(:already_participant)
    expect(written).to eq(before_count)
  end

  it 'refuses somebody deactivated, of another organisation, and oneself' do
    deactivated = member_of(projects: [project], active: false)
    outsider = create(:user)
    before_count = written

    codes = Prosopite.pause { [deactivated, outsider, creator].map { |user| add(user).code } }
    expect(codes).to all(eq(:invalid_recipient))
    expect(written).to eq(before_count)
  end

  it 'refuses whoever does not read the conversation, an account admin who does not take part included' do
    admin = member_of(role: admin_role)
    deactivated_participant = member_of(projects: [project])
    create(:conversation_participant, conversation: conversation, user: deactivated_participant)
    Membership.where(user_id: deactivated_participant.id).update_all(active: false)
    before_count = written

    candidate = member_of(role: admin_role)
    codes = Prosopite.pause { [admin, newcomer, deactivated_participant].map { |asker| add(candidate, as: asker).code } }
    expect(codes).to all(eq(:forbidden))
    expect(written).to eq(before_count)
  end

  it 'takes the conversation row first, then the participant rows, then the notification rows' do
    left_unread_row(newcomer)
    locks = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      table = payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].include?(' FOR ')
      # A lock of the job queue after the commit is no part of the order.
      locks << table if %w[conversations conversation_participants notifications].include?(table)
    end

    add(newcomer)

    ActiveSupport::Notifications.unsubscribe(subscriber)
    expect(locks.uniq).to eq(%w[conversations notifications])
  end
end
