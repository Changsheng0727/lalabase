# frozen_string_literal: true

require 'rails_helper'

# What:  removing a person from a conversation (Actors::RemoveConversationParticipant).
#        Any participant may remove anybody but the creator and themselves.
#        The participant row is deleted, never flagged; the read point of the
#        person goes into the conversation's read_by_departed_position; the history
#        says who removed whom, in ids. The removed person's inbox row stays
#        stored and drops out of every list by the read rule.
# Why:   the participant row is the whole permission. Removing must end reading
#        at once, and must never leave a conversation nobody can see or delete.
# How:   the removed person is asked through the same scopes the pages use; every
#        refusal counts that nothing changed.
RSpec.describe Actors::RemoveConversationParticipant, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:creator) { member_of }
  let(:colleague) { member_of }
  let(:leaver) { member_of }
  let(:conversation) { create(:conversation, creator: creator, title: 'Budget') }
  let(:start) { Time.zone.local(2026, 12, 8, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [creator, colleague, leaver].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(active: true)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: member_role, active: active)
    User.find(user.id)
  end

  def remove(user, as: colleague, at: start + 10.minutes)
    travel_to(at)
    described_class.call(conversation: Conversation.find(conversation.id), person: user, current_user: as)
  end

  def message(by:, at:)
    travel_to(at)
    Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Hallo' },
                                    current_user: by).resource
  end

  def read(user, post)
    Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: user,
                                      up_to: post.id)
  end

  def participant(user)
    ConversationParticipant.find_by(conversation_id: conversation.id, user_id: user.id)
  end

  def state
    [ConversationParticipant.where(conversation_id: conversation.id).count, ConversationPost.count]
  end

  it 'deletes the row: the person reads nothing more, and the inbox row stays stored but unseen' do
    message(by: creator, at: start + 1.minute)
    row = Notification.find_by!(notifiable: conversation, recipient_id: leaver.id)

    result = remove(leaver)

    expect(result).to be_success
    expect(participant(leaver)).to be_nil
    expect(Conversation.visible_to(leaver)).not_to include(conversation)
    expect(ConversationPost.visible_to(leaver).where(conversation_id: conversation.id)).to be_empty
    expect(Notification.exists?(row.id)).to be(true)
    expect(row.reload).to be_unread
    expect(Notification.readable(Notification.where(id: row.id), leaver, organisation)).to be_empty
  end

  it 'writes one system entry of ids and no name' do
    remove(leaver)

    entry = ConversationPost.where(conversation_id: conversation.id).sole
    expect(entry).to have_attributes(kind: 'system', system_event: 'participant_removed', user_id: colleague.id,
                                     subject_user_id: leaver.id, second_user_id: nil, invitation_id: nil)
    expect(ActionText::RichText.where(record: entry)).to be_empty
    stored = entry.attributes.values.map(&:to_s).join(' ')
    names = [leaver.first_name, leaver.last_name, leaver.email, colleague.first_name, colleague.email].compact_blank
    expect(stored).not_to include(*names)
  end

  it "folds the person's read point into the conversation and never moves it back" do
    first = message(by: creator, at: start + 1.minute)
    second = message(by: creator, at: start + 2.minutes)
    read(leaver, second)
    read(colleague, first)

    remove(leaver, as: creator)
    expect(Conversation.find(conversation.id).read_by_departed_position).to eq(second.position)

    remove(colleague, as: creator)
    expect(Conversation.find(conversation.id).read_by_departed_position).to eq(second.position)
  end

  it 'ends the mute of the person with the participation' do
    Actors::MuteConversation.call(conversation: Conversation.find(conversation.id), current_user: leaver, muted: true)
    expect(Conversation.find(conversation.id).muted_by?(leaver)).to be(true)

    remove(leaver)

    expect(NotificationSubscription.where(subscribable: conversation, user_id: leaver.id)).to be_empty
  end

  it 'signals the open pages after the commit, so a removed page leaves and the others redraw the people' do
    allow(Conversations::LiveSignal).to receive(:call)

    remove(leaver)

    entry = ConversationPost.where(conversation_id: conversation.id).sole
    expect(Conversations::LiveSignal).to have_received(:call)
      .with(conversation_id: conversation.id, position: entry.position, organisation: organisation)
  end

  it 'never removes the creator, and nobody removes themselves' do
    before_state = state

    expect(remove(creator).code).to eq(:creator)
    expect(remove(creator, as: creator).code).to eq(:creator)
    expect(remove(colleague, as: colleague).code).to eq(:self)
    expect(state).to eq(before_state)
  end

  it 'refuses a person without a row, and whoever does not read the conversation' do
    outsider = member_of
    deactivated = member_of
    create(:conversation_participant, conversation: conversation, user: deactivated)
    Membership.where(user_id: deactivated.id).update_all(active: false)
    before_state = state

    expect(remove(outsider).code).to eq(:not_participant)
    expect(remove(leaver, as: outsider).code).to eq(:forbidden)
    expect(remove(leaver, as: deactivated).code).to eq(:forbidden)
    expect(state).to eq(before_state)
  end

  it 'removes a deactivated member, whose row would otherwise wait for the membership' do
    Membership.where(user_id: leaver.id).update_all(active: false)

    expect(remove(leaver)).to be_success
    expect(participant(leaver)).to be_nil
  end

  it 'takes the conversation row first, then the participant row, then nothing of the inbox' do
    message(by: creator, at: start + 1.minute)
    locks = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      table = payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].include?(' FOR ')
      # A lock of the job queue after the commit is no part of the order.
      locks << table if %w[conversations conversation_participants notifications].include?(table)
    end

    remove(leaver)

    ActiveSupport::Notifications.unsubscribe(subscriber)
    expect(locks.uniq).to eq(%w[conversations conversation_participants])
  end
end
