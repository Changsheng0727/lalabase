# frozen_string_literal: true

require 'rails_helper'

# What:  muting a conversation (Actors::MuteConversation): a NotificationSubscription
#        in mode mute for the person and the conversation. A muted participant gets
#        no inbox row for a new message (Notifications::ConversationNotifier); the
#        one question whether somebody is muted is Conversation#muted_by?.
# Why:   a subscription names its subject by id; for a conversation the person
#        does not read it would be a stored fact about a conversation they cannot
#        see, so the model refuses it (the access branch it lacked for anything
#        but tickets and projects).
RSpec.describe Actors::MuteConversation, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:author) { member_of }
  let(:reader) { member_of }
  let(:other_reader) { member_of }
  let(:conversation) { create(:conversation, creator: author) }
  let(:start) { Time.zone.local(2026, 12, 8, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [author, reader, other_reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: member_role, active: true)
    User.find(user.id)
  end

  def mute(user, muted: true)
    described_class.call(conversation: Conversation.find(conversation.id), current_user: user, muted: muted)
  end

  def message(by: author, at: start + 1.minute)
    travel_to(at)
    Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Hallo' },
                                    current_user: by)
  end

  def rows_for(user)
    Notification.where(notifiable: conversation, recipient_id: user.id)
  end

  it 'mutes the person and nobody else' do
    expect(mute(reader)).to be_success

    current = Conversation.find(conversation.id)
    expect(current.muted_by?(reader)).to be(true)
    expect(current.muted_by?(other_reader)).to be(false)
    expect(NotificationSubscription.where(subscribable: conversation).sole)
      .to have_attributes(user_id: reader.id, mode: 'mute', organisation_id: organisation.id)
  end

  it 'gives a muted participant no row for a new message, and the others theirs' do
    mute(reader)

    expect(message).to be_success

    expect(rows_for(reader)).to be_empty
    expect(rows_for(other_reader).count).to eq(1)
  end

  it 'leaves an unread row of a muted participant as it was' do
    message(at: start + 1.minute)
    row = rows_for(reader).sole
    mute(reader)

    message(at: start + 2.minutes)

    expect(row.reload).to have_attributes(group_count: 1)
    expect(row.payload['post_ids'].size).to eq(1)
  end

  it 'ends the mute: the next message comes as a row again' do
    mute(reader)
    expect(mute(reader, muted: false)).to be_success

    expect(Conversation.find(conversation.id).muted_by?(reader)).to be(false)
    message
    expect(rows_for(reader).count).to eq(1)
  end

  it 'mutes once, however often it is asked' do
    results = Prosopite.pause { [mute(reader), mute(reader), mute(reader, muted: false), mute(reader, muted: false)] }

    expect(results).to all(be_success)
    expect(NotificationSubscription.where(subscribable: conversation)).to be_empty
  end

  it 'refuses whoever does not read the conversation, and writes nothing' do
    outsider = member_of

    expect(mute(outsider).code).to eq(:forbidden)
    expect(NotificationSubscription.where(subscribable: conversation)).to be_empty
  end

  it 'refuses a stored mute for a conversation the person does not read' do
    outsider = member_of
    subscription = NotificationSubscription.new(user: outsider, subscribable: conversation, organisation: organisation,
                                                mode: 'mute')

    expect(subscription).not_to be_valid
    expect(subscription.errors.details[:base]).to include(error: :no_conversation_access)

    expect(NotificationSubscription.new(user: reader, subscribable: conversation, organisation: organisation,
                                        mode: 'mute')).to be_valid
  end
end
