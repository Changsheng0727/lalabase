# frozen_string_literal: true

require 'rails_helper'

# What: reading a conversation up to the newest message a person was shown. Their
#   read mark moves forward only, and their inbox row is read only as far as that:
#   with later messages of others on it, it stays unread and counts those.
# Why: a message that was never shown must never count as seen, and the same row
#   comes back with the next message.
# How the examples are built: messages are written through the actor that writes them
#   in the application, so the row is the one a reader really gets; every refusal
#   stands next to the same person getting through.
RSpec.describe Actors::MarkConversationRead, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member_of(organisation) }
  let(:reader) { member_of(organisation) }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord GmbH') }
  let(:other_conversation) { create(:conversation, creator: author, title: 'Rechnung Süd') }
  let(:start) { Time.zone.local(2026, 11, 24, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [conversation, other_conversation].each do |each_conversation|
      [author, reader].each { |user| create(:conversation_participant, conversation: each_conversation, user: user) }
    end
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(org, active: true)
    user = create(:user)
    create(:membership, user: user, organisation: org, role: create(:role, organisation: org), active: active)
    User.find(user.id)
  end

  def write(at:, as: author, into: conversation)
    travel_to(at)
    result = Actors::PostToConversation.call(conversation: into, params: { body: 'Neuer Stand.' }, current_user: as)
    raise "post failed: #{result.errors.inspect}" unless result.success?

    result.resource
  end

  def read(up_to, as: reader, into: conversation, at: start + 1.hour)
    travel_to(at)
    described_class.call(conversation: into, current_user: as, up_to: up_to)
  end

  def row
    Notification.find_by!(notifiable: conversation, recipient_id: reader.id)
  end

  # How far a person has read: the position of the newest message they were
  # shown, 0 for nothing.
  def read_mark(user = reader)
    conversation.conversation_participants.find_by!(user_id: user.id).last_read_position
  end

  it 'reads the row when the newest message was shown, and moves the read mark to it' do
    write(at: start + 1.minute)
    last = write(at: start + 2.minutes)
    expect(row).to have_attributes(state: 'queued', group_count: 2)

    result = read(last.id)

    expect(result).to be_success
    expect(result.resource.user_id).to eq(reader.id)
    expect(row).to have_attributes(state: 'read', read_at: start + 1.hour, group_count: 2)
    expect(read_mark).to eq(last.position)
  end

  it 'leaves the row unread from the first message that was not shown' do
    shown = write(at: start + 1.minute)
    second = write(at: start + 2.minutes)
    third = write(at: start + 3.minutes)
    expect(row).to have_attributes(state: 'queued', group_count: 3)

    read(shown.id)

    expect(row).to have_attributes(state: 'queued', read_at: nil, group_count: 2, first_event_at: second.created_at,
                                   happened_at: third.created_at)
    expect(row.payload).to include('first_post_id' => second.id, 'last_post_id' => third.id)
    expect(read_mark).to eq(shown.position)
  end

  it "counts no message of the reader's own as unseen" do
    shown = write(at: start + 1.minute)
    write(at: start + 2.minutes, as: reader)
    later = write(at: start + 3.minutes)
    expect(row).to have_attributes(state: 'queued', group_count: 2)

    read(shown.id)

    expect(row).to have_attributes(state: 'queued', group_count: 1, first_event_at: later.created_at)
    expect(row.payload).to include('first_post_id' => later.id)
  end

  it 'counts nothing the row does not stand for, such as messages from a time without membership' do
    other_author = member_of(organisation)
    create(:conversation_participant, conversation: conversation, user: other_author)
    shown_first = write(at: start + 1.minute)
    membership = Membership.find_by!(user_id: reader.id, organisation_id: organisation.id)
    membership.update!(active: false)
    missed = write(at: start + 2.minutes)
    write(at: start + 3.minutes, as: other_author)
    membership.update!(active: true)
    expect(row).to have_attributes(state: 'queued', group_count: 1, happened_at: shown_first.created_at)

    read(missed.id, as: User.find(reader.id))

    expect(row.state).to eq('read')
  end

  it 'keeps a gap without membership out of the row after another notified post' do
    other_author = member_of(organisation)
    create(:conversation_participant, conversation: conversation, user: other_author)
    shown = write(at: start + 1.minute)
    membership = Membership.find_by!(user_id: reader.id, organisation_id: organisation.id)
    membership.update!(active: false)
    write(at: start + 2.minutes, as: other_author)
    write(at: start + 3.minutes, as: other_author)
    membership.update!(active: true)
    later = write(at: start + 4.minutes)
    expect(row).to have_attributes(group_count: 2, actor_id: author.id)

    read(shown.id)

    expect(row).to have_attributes(state: 'queued', group_count: 1, first_event_at: later.created_at)
    expect(row.payload).to include('first_post_id' => later.id, 'last_post_id' => later.id,
                                   'post_ids' => [later.id], 'actor_ids' => [author.id])
    # A stale acknowledgement must not bring the already acknowledged post back.
    read(shown.id)
    expect(row.group_count).to eq(1)
    expect(row.payload['post_ids']).to eq([later.id])
  end

  it 'reads a backlog using metadata without loading any message bodies or post models' do
    shown = write(at: start + 1.minute)
    # Each write is a separate operation, not a query loop of the read below.
    later = Prosopite.pause { 4.times.map { |i| write(at: start + (i + 2).minutes) } }
    # Observe the SQL fields and model instantiation, not timing or memory limits.
    # Even the shown post needs only its id and time to acknowledge it.
    queries = []
    instances = []
    sql = ->(event) { queries << event.payload[:sql] if event.payload[:sql].match?(/SELECT.*FROM "conversation_posts"/m) }
    instantiated = ->(event) { instances << event.payload if event.payload[:class_name] == 'ConversationPost' }

    ActiveSupport::Notifications.subscribed(sql, 'sql.active_record') do
      ActiveSupport::Notifications.subscribed(instantiated, 'instantiation.active_record') { read(shown.id) }
    end

    expect(row.group_count).to eq(later.size)
    expect(queries).not_to be_empty
    expect(queries.join("\n")).not_to match(/"conversation_posts"\.\*|plain_text_version/)
    expect(instances).to be_empty
  end

  %w[read archived].each do |state|
    it "does not query the remaining posts of an already #{state} row" do
      shown = write(at: start + 1.minute)
      write(at: start + 2.minutes)
      row.update!(state: state)
      queries = []
      sql = ->(event) { queries << event.payload[:sql] if event.payload[:sql].match?(/SELECT.*FROM "conversation_posts"/m) }

      ActiveSupport::Notifications.subscribed(sql, 'sql.active_record') { read(shown.id) }

      expect(row.state).to eq(state)
      expect(queries.size).to eq(1) # Only validate the explicitly shown post.
    end
  end

  it "counts no entry of the reader's own as unseen, also one that did not move the read mark" do
    shown = write(at: start + 1.minute)
    travel_to(start + 2.minutes)
    own_entry = create(:conversation_post, :system, conversation: conversation, user: reader)
    later = write(at: start + 3.minutes)
    expect(own_entry.user_id).to eq(reader.id)
    expect(read_mark).to eq(0)
    expect(row).to have_attributes(state: 'queued', group_count: 2)

    read(shown.id)

    expect(row).to have_attributes(state: 'queued', group_count: 1, first_event_at: later.created_at)
    expect(row.payload).to include('first_post_id' => later.id)
  end

  it "counts no message of the reader's own as unseen, also one that did not move the read mark" do
    shown = write(at: start + 1.minute)
    travel_to(start + 2.minutes)
    own = create(:conversation_post, conversation: conversation, user: reader)
    later = write(at: start + 3.minutes)
    expect(own).to be_message
    expect(read_mark).to eq(0)
    expect(row).to have_attributes(state: 'queued', group_count: 2)

    read(shown.id)

    expect(row).to have_attributes(state: 'queued', group_count: 1, first_event_at: later.created_at)
    expect(row.payload).to include('first_post_id' => later.id)
  end

  it 'counts no system entry of another as an unseen message' do
    shown = write(at: start + 1.minute)
    travel_to(start + 2.minutes)
    create(:conversation_post, :system, conversation: conversation, user: author)
    later = write(at: start + 3.minutes)
    expect(row).to have_attributes(state: 'queued', group_count: 2)

    read(shown.id)

    expect(row).to have_attributes(state: 'queued', group_count: 1, first_event_at: later.created_at)
    expect(row.payload).to include('first_post_id' => later.id)
  end

  it 'keeps only the authors of the unseen messages on the row' do
    other_author = member_of(organisation)
    create(:conversation_participant, conversation: conversation, user: other_author)
    shown = write(at: start + 1.minute)
    later = write(at: start + 2.minutes, as: other_author)
    expect(row.payload['actor_ids']).to eq([author.id, other_author.id])

    read(shown.id)

    expect(row).to have_attributes(group_count: 1, actor_id: other_author.id)
    expect(row.payload).to include('actor_ids' => [other_author.id], 'first_post_id' => later.id)
  end

  it 'never moves the read mark back, and counts from it' do
    first = write(at: start + 1.minute)
    second = write(at: start + 2.minutes)
    read(second.id)
    expect(row.state).to eq('read')
    third = write(at: start + 3.minutes)
    expect(row).to have_attributes(state: 'queued', group_count: 1)

    read(first.id, at: start + 2.hours)

    expect(read_mark).to eq(second.position)
    expect(row).to have_attributes(state: 'queued', group_count: 1, first_event_at: third.created_at)
    expect(row.payload).to include('first_post_id' => third.id)
  end

  it 'refuses a message of another conversation and writes nothing' do
    foreign = write(at: start + 1.minute, into: other_conversation)
    write(at: start + 2.minutes)
    expect(row.state).to eq('queued')

    result = read(foreign.id)

    expect(result.code).to eq(:invalid_post)
    expect(result.errors).to eq([I18n.t('services.actors.conversations.invalid_post')])
    expect(row.state).to eq('queued')
    expect(read_mark).to eq(0)
  end

  it 'refuses an id that names no message' do
    write(at: start + 1.minute)

    expect(read(SecureRandom.uuid).code).to eq(:invalid_post)
    expect(read('not-an-id').code).to eq(:invalid_post)
    expect(row.state).to eq('queued')
  end

  it 'refuses a member who takes no part before it looks at the message' do
    outsider = member_of(organisation)
    shown = write(at: start + 1.minute)
    expect(read(shown.id)).to be_success

    result = read(shown.id, as: outsider)

    expect(result.code).to eq(:forbidden)
    expect(result.errors).to eq([I18n.t('services.actors.conversations.forbidden')])
  end

  it 'refuses a participant whose membership is not active any more' do
    shown = write(at: start + 1.minute)
    Membership.find_by!(user_id: reader.id, organisation_id: organisation.id).update!(active: false)

    result = read(shown.id, as: User.find(reader.id))

    expect(result.code).to eq(:forbidden)
    expect(row.state).to eq('queued')
    expect(read_mark).to eq(0)
  end

  # The order of the messages of a conversation is their position, handed out
  # under the lock of the conversation, and the read mark is a position. Until
  # 2026-11-30 the mark was the time of the shown message and "after it" meant
  # "created later": two messages of one instant were one message, and a message
  # stamped by a slower clock stood before a mark that had already passed it.
  describe 'messages the clock cannot tell apart' do
    it 'keeps the second of two messages of one instant unread when only the first was shown' do
      shown = write(at: start + 1.minute)
      unseen = write(at: start + 1.minute)
      expect(unseen.created_at).to eq(shown.created_at)
      expect(row).to have_attributes(state: 'queued', group_count: 2)

      read(shown.id)

      expect(row).to have_attributes(state: 'queued', read_at: nil, group_count: 1)
      expect(row.payload).to include('first_post_id' => unseen.id, 'last_post_id' => unseen.id, 'post_ids' => [unseen.id])
    end

    it 'reads the row when the second of two messages of one instant was shown' do
      write(at: start + 1.minute)
      second = write(at: start + 1.minute)

      read(second.id)

      expect(row).to have_attributes(state: 'read', group_count: 2)
    end

    it 'keeps a later message unread whose clock stands before the message that was shown' do
      shown = write(at: start + 5.minutes)
      late = write(at: start + 1.minute)
      expect(late.created_at).to be < shown.created_at
      expect(row).to have_attributes(state: 'queued', group_count: 2)

      read(shown.id)

      expect(row).to have_attributes(state: 'queued', read_at: nil, group_count: 1)
      expect(row.payload).to include('first_post_id' => late.id, 'last_post_id' => late.id, 'post_ids' => [late.id])
    end

    it 'brings the row back for a later message whose clock stands before the read mark' do
      shown = write(at: start + 5.minutes)
      read(shown.id)
      expect(row.state).to eq('read')

      late = write(at: start + 1.minute)

      expect(row).to have_attributes(state: 'queued', group_count: 1)
      expect(row.payload).to include('first_post_id' => late.id, 'last_post_id' => late.id)

      read(shown.id, at: start + 2.hours)

      expect(row).to have_attributes(state: 'queued', read_at: nil, group_count: 1)
      expect(row.payload).to include('post_ids' => [late.id])
    end
  end

  it 'books the read of a person without a row and writes no row' do
    earlier = write(at: start + 1.minute, as: reader)
    write(at: start + 2.minutes, as: reader)
    expect(Notification.where(notifiable: conversation, recipient_id: author.id)).to exist
    expect(Notification.where(notifiable: conversation, recipient_id: reader.id)).not_to exist

    result = read(earlier.id)

    expect(result).to be_success
    expect(Notification.where(notifiable: conversation, recipient_id: reader.id)).not_to exist
  end
end
