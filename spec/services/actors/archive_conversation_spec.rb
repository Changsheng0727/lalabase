# frozen_string_literal: true

require 'rails_helper'

# What:  archiving a conversation (Actors::ArchiveConversation). The archive is the
#        person's own, on their participant row (archived_at); it takes the
#        conversation out of their list and its inbox row out of their unread
#        count. A new message takes the conversation out of everybody's archive,
#        unless they muted it.
# Why:   "Archivieren" must not hide the conversation from anybody else, and must
#        not hide a new message from a person who only tidied their list.
RSpec.describe Actors::ArchiveConversation, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:author) { member_of }
  let(:reader) { member_of }
  let(:conversation) { create(:conversation, creator: author) }
  let(:start) { Time.zone.local(2026, 12, 8, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(role: member_role)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    User.find(user.id)
  end

  def archive(user, archived: true, at: start + 5.minutes)
    travel_to(at)
    described_class.call(conversation: Conversation.find(conversation.id), current_user: user, archived: archived)
  end

  def message(by: author, at: start + 1.minute)
    travel_to(at)
    Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Hallo' },
                                    current_user: by)
  end

  def participant(user)
    ConversationParticipant.find_by!(conversation_id: conversation.id, user_id: user.id)
  end

  def row_of(user)
    Notification.find_by(notifiable: conversation, recipient_id: user.id)
  end

  it "archives the person's own participation and takes the row out of the unread count" do
    message
    expect(row_of(reader)).to be_unread

    expect(archive(reader)).to be_success

    expect(participant(reader).archived_at).to eq(start + 5.minutes)
    expect(participant(author).archived_at).to be_nil
    expect(row_of(reader)).to be_state_archived
    expect(Conversation.archived_by(reader)).to contain_exactly(conversation)
    expect(Conversation.not_archived_by(reader)).to be_empty
    expect(Conversation.not_archived_by(author)).to contain_exactly(conversation)
  end

  # The archive hid the row; taking the conversation out shows it again as the
  # read mark says, not as read: nobody read the message.
  it 'takes it out of the archive again with the row unread while a message on it is unread' do
    message
    archive(reader)

    expect(archive(reader, archived: false)).to be_success

    expect(participant(reader).archived_at).to be_nil
    expect(row_of(reader)).to be_unread
    expect(row_of(reader).group_count).to eq(1)
  end

  it 'counts only what stands behind a read booked while it was archived' do
    first = message.resource
    second = message(at: start + 2.minutes).resource
    archive(reader)
    Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                      up_to: first.id)

    archive(reader, archived: false, at: start + 6.minutes)

    row = row_of(reader)
    expect(row).to be_unread
    expect(row.group_count).to eq(1)
    expect(row.payload['post_ids']).to eq([second.id])
  end

  it 'takes it out of the archive with the row read when everything on it was read' do
    post = message.resource
    Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                      up_to: post.id)
    archive(reader)

    archive(reader, archived: false, at: start + 6.minutes)

    expect(row_of(reader)).to be_state_read
    expect(row_of(reader).archived_at).to be_nil
  end

  it 'comes back with a new message of somebody else, row and all' do
    archive(reader)

    message(at: start + 10.minutes)

    expect(participant(reader).archived_at).to be_nil
    expect(row_of(reader)).to be_unread
  end

  # Brought back by a message, the row is what it was taken out by hand, with the
  # new message on it: the messages from before the archive are no less unread.
  it 'comes back with a new message and keeps the messages from before the archive unread' do
    first = message.resource
    second = message(at: start + 2.minutes).resource
    archive(reader)

    third = message(at: start + 10.minutes).resource

    row = row_of(reader)
    expect(row).to be_unread
    expect(row.group_count).to eq(3)
    expect(row.payload['post_ids']).to eq([first.id, second.id, third.id])
    expect(row.payload['first_post_id']).to eq(first.id)
    expect(row.payload['last_post_id']).to eq(third.id)
  end

  it 'comes back with a new message and counts only what stands behind a read booked in the archive' do
    first = message.resource
    second = message(at: start + 2.minutes).resource
    archive(reader)
    Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                      up_to: first.id)

    third = message(at: start + 10.minutes).resource

    row = row_of(reader)
    expect(row.group_count).to eq(2)
    expect(row.payload['post_ids']).to eq([second.id, third.id])
  end

  it 'comes back with the new message alone when everything before the archive was read' do
    post = message.resource
    Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                      up_to: post.id)
    archive(reader)

    third = message(at: start + 10.minutes).resource

    row = row_of(reader)
    expect(row).to be_unread
    expect(row.group_count).to eq(1)
    expect(row.payload['post_ids']).to eq([third.id])
  end

  it 'comes back with a message of the person themselves' do
    archive(author)

    message(by: author, at: start + 10.minutes)

    expect(participant(author).archived_at).to be_nil
  end

  it 'stays in the archive of a person who muted it, without a row' do
    archive(reader)
    Actors::MuteConversation.call(conversation: Conversation.find(conversation.id), current_user: reader, muted: true)

    message(at: start + 10.minutes)

    expect(participant(reader).archived_at).to eq(start + 5.minutes)
    expect(row_of(reader)).to be_nil
  end

  it 'stays in the archive when only the people change' do
    newcomer = member_of(role: create(:admin_role, organisation: organisation))
    archive(reader)

    added = Actors::AddConversationParticipant.call(conversation: Conversation.find(conversation.id), person: newcomer,
                                                    current_user: author)

    expect(added).to be_success

    expect(participant(reader).archived_at).to eq(start + 5.minutes)
  end

  it 'refuses whoever does not read the conversation' do
    outsider = member_of

    expect(archive(outsider).code).to eq(:forbidden)
    expect(ConversationParticipant.where(conversation_id: conversation.id).where.not(archived_at: nil)).to be_empty
  end
end
