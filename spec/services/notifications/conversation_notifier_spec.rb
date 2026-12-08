# frozen_string_literal: true

require 'rails_helper'

# What: one post of a conversation and the inbox rows it writes. One in-app row per
#   recipient and conversation: written for the first post, folded while unread,
#   brought back once read, written again when it is gone. No row names a project or
#   holds a text.
# Why: a conversation is correspondence between the people in it. Its rows go to the
#   people the read rule names (Conversation#visible_participants) and to nobody else,
#   and a row is the same row for the whole conversation, so the inbox shows one line.
# How the examples are built: a "no row" is only believed next to a row the same call
#   wrote, and the payload is read as the database holds it. Three readers take part,
#   so the detection of repeated queries sees the loop over the recipients.
RSpec.describe Notifications::ConversationNotifier, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member_of(organisation) }
  let(:first_reader) { member_of(organisation) }
  let(:second_reader) { member_of(organisation) }
  let(:third_reader) { member_of(organisation) }
  let(:readers) { [first_reader, second_reader, third_reader] }
  let(:conversation) do
    create(:conversation, creator: author, title: 'Budget Nord GmbH', project: create(:project, organisation: organisation))
  end
  let(:start) { Time.zone.local(2026, 11, 24, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    ([author] + readers).each { |user| create(:conversation_participant, conversation: conversation, user: user) }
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

  def post_by(user, at:, body: 'Hier ist der Stand.')
    travel_to(at)
    create(:conversation_post, conversation: conversation, user: user, body: body)
  end

  def rows
    Notification.where(notifiable: conversation)
  end

  def row_of(user)
    rows.find_by!(recipient_id: user.id)
  end

  def fingerprint_of(user)
    Digest::SHA256.hexdigest("conversation_posted:#{conversation.id}:#{user.id}:in_app")
  end

  describe 'the first post' do
    it 'writes one row per reader and none for the author' do
      post = post_by(author, at: start + 1.minute)

      returned = described_class.call(post: post).rows

      expect(rows.count).to eq(3)
      expect(rows.pluck(:recipient_id)).to match_array(readers.map(&:id))
      expect(rows.where(recipient_id: author.id)).not_to exist
      expect(returned).to match_array(rows.to_a)
    end

    it 'writes the row as a conversation row of this post' do
      post = post_by(author, at: start + 1.minute)

      described_class.call(post: post)

      row = row_of(first_reader)
      expect(row).to have_attributes(
        organisation_id: organisation.id, recipient_id: first_reader.id, actor_id: author.id,
        notifiable_type: 'Conversation', notifiable_id: conversation.id, event_type: 'conversation_posted',
        channel: 'in_app', state: 'queued', priority: Notifications::Constants::PRIORITY_NORMAL,
        score: Notifications::ScoreCalculator::DEFAULT_EVENT_SCORE, group_count: 1,
        group_key: "conversation:#{conversation.id}", first_event_at: post.created_at,
        happened_at: post.created_at, last_event_at: start + 1.minute,
        dedupe_fingerprint: fingerprint_of(first_reader)
      )
    end

    it 'names no project, although the conversation carries one' do
      expect(conversation.project_id).to be_present
      post = post_by(author, at: start + 1.minute)

      described_class.call(post: post)

      expect(rows.count).to eq(3)
      expect(rows.where.not(project_id: nil)).not_to exist
    end

    it 'holds post ids and actor ids in the payload, and no text' do
      expect(conversation.title).to eq('Budget Nord GmbH')
      post = post_by(author, at: start + 1.minute, body: 'Das Angebot steht.')

      described_class.call(post: post)

      payload = Notification.find(row_of(first_reader).id).payload
      expect(payload).to eq('first_post_id' => post.id, 'last_post_id' => post.id,
                            'post_ids' => [post.id], 'actor_ids' => [author.id])
      uuid = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
      rows.pluck(:payload).each do |each_payload|
        expect(each_payload.keys).to contain_exactly('first_post_id', 'last_post_id', 'post_ids', 'actor_ids')
        expect(each_payload.values.flatten).to all(match(uuid))
      end
      expect(rows.pluck(:payload).to_json).not_to include('Budget', 'Angebot')
    end

    it 'writes no row for a participant whose membership is not active' do
      Membership.find_by!(user_id: third_reader.id, organisation_id: organisation.id).update!(active: false)
      post = post_by(author, at: start + 1.minute)

      described_class.call(post: post)

      expect(rows.pluck(:recipient_id)).to contain_exactly(first_reader.id, second_reader.id)
      expect(rows.where(recipient_id: third_reader.id)).not_to exist
    end

    it 'writes no row for a member who takes no part' do
      outsider = member_of(organisation)
      post = post_by(author, at: start + 1.minute)

      described_class.call(post: post)

      expect(rows.count).to eq(3)
      expect(rows.where(recipient_id: outsider.id)).not_to exist
    end

    it 'writes nothing when the author is alone among the readers' do
      Membership.where(user_id: readers.map(&:id), organisation_id: organisation.id).update_all(active: false)
      expect(conversation.visible_participants).to contain_exactly(author)
      post = post_by(author, at: start + 1.minute)

      expect(described_class.call(post: post).rows).to eq([])
      expect(rows).not_to exist
    end
  end

  describe 'a later post while the row is unread' do
    it 'folds into the same row: count, last post and actors, the first post kept' do
      first = post_by(author, at: start + 1.minute)
      described_class.call(post: first)
      reply = post_by(second_reader, at: start + 2.minutes)

      returned = described_class.call(post: reply).rows

      row = Notification.find(row_of(first_reader).id)
      expect(row).to have_attributes(group_count: 2, state: 'queued', actor_id: second_reader.id,
                                     first_event_at: first.created_at, happened_at: reply.created_at)
      expect(row.payload).to eq('first_post_id' => first.id, 'last_post_id' => reply.id,
                                'post_ids' => [first.id, reply.id],
                                'actor_ids' => [author.id, second_reader.id])
      expect(rows.where(recipient_id: first_reader.id).count).to eq(1)
      expect(returned.map(&:recipient_id)).to eq([author.id])
    end

    # The post that is written is the newest of its conversation (its position
    # says so), whatever its clock says. It leads the row: its author is the
    # row's actor and it is the row's last post. Until 2026-11-30 a post stamped
    # earlier than the one before left the row naming the older post as its
    # last one, and a read up to that one read the row.
    it 'leads the row also when its clock stands behind the post before, or with it' do
      first = post_by(author, at: start + 5.minutes)
      described_class.call(post: first)
      behind = post_by(second_reader, at: start + 1.minute)
      described_class.call(post: behind)
      level = post_by(third_reader, at: start + 5.minutes)
      described_class.call(post: level)
      expect([first, behind, level].map(&:position)).to eq([1, 2, 3])

      row = row_of(first_reader)
      # first_event_at stays the time of the row's first post (first_post_id), the
      # first in the order of the conversation; the row's time never runs back.
      expect(row).to have_attributes(group_count: 3, actor_id: third_reader.id, happened_at: start + 5.minutes,
                                     first_event_at: start + 5.minutes)
      expect(row.payload).to include('first_post_id' => first.id, 'last_post_id' => level.id,
                                     'post_ids' => [first.id, behind.id, level.id],
                                     'actor_ids' => [author.id, second_reader.id, third_reader.id])
      expect(row_of(third_reader).payload).to include('last_post_id' => behind.id)
      expect(row_of(third_reader).actor_id).to eq(second_reader.id)
    end

    it 'keeps one fingerprint for the conversation and the reader' do
      described_class.call(post: post_by(author, at: start + 1.minute))
      first_fingerprint = row_of(first_reader).dedupe_fingerprint

      described_class.call(post: post_by(author, at: start + 2.minutes))

      expect(row_of(first_reader).dedupe_fingerprint).to eq(first_fingerprint)
      expect(first_fingerprint).to eq(fingerprint_of(first_reader))
    end
  end

  describe 'a later post after the row was read or archived' do
    it 'brings the read row back with this post alone' do
      described_class.call(post: post_by(author, at: start + 1.minute))
      described_class.call(post: post_by(author, at: start + 2.minutes))
      row = row_of(first_reader)
      row.mark_as_read!
      expect(Notification.find(row.id)).to have_attributes(state: 'read', group_count: 2)
      later = post_by(author, at: start + 3.minutes)

      returned = described_class.call(post: later).rows

      reopened = Notification.find(row.id)
      expect(reopened).to have_attributes(state: 'queued', read_at: nil, group_count: 1,
                                          first_event_at: later.created_at, happened_at: later.created_at)
      expect(reopened.payload).to eq('first_post_id' => later.id, 'last_post_id' => later.id,
                                     'post_ids' => [later.id],
                                     'actor_ids' => [author.id])
      expect(rows.where(recipient_id: first_reader.id).count).to eq(1)
      expect(returned.map(&:id)).to include(row.id)
    end

    # As it comes back when taken out of the archive by hand
    # (Conversations::RowBackFromArchive): the archive read nothing.
    it 'brings an archived row back as the read mark leaves it, with this post' do
      first = post_by(author, at: start + 1.minute)
      described_class.call(post: first)
      row = row_of(first_reader)
      row.archive!
      expect(Notification.find(row.id).state).to eq('archived')
      later = post_by(author, at: start + 2.minutes)

      returned = described_class.call(post: later).rows

      back = Notification.find(row.id)
      expect(back).to have_attributes(state: 'queued', archived_at: nil, group_count: 2,
                                      first_event_at: first.created_at, happened_at: later.created_at)
      expect(back.payload).to include('first_post_id' => first.id, 'last_post_id' => later.id,
                                      'post_ids' => [first.id, later.id])
      expect(returned.map(&:id)).to include(row.id)
    end

    it 'brings an archived row back with this post alone when its reader had read everything on it' do
      first = post_by(author, at: start + 1.minute)
      described_class.call(post: first)
      ConversationParticipant.where(conversation: conversation, user: first_reader)
                             .update_all(last_read_position: first.position)
      row = row_of(first_reader)
      row.archive!
      later = post_by(author, at: start + 2.minutes)

      returned = described_class.call(post: later).rows

      back = Notification.find(row.id)
      expect(back).to have_attributes(state: 'queued', archived_at: nil, group_count: 1)
      expect(back.payload['post_ids']).to eq([later.id])
      expect(returned.map(&:id)).to include(row.id)
    end

    # Rows written before rows recorded their posts (until 2026-11-29) name none.
    # Such a row cannot tell what was unread: it comes back with this post alone,
    # and the post is written all the same.
    it 'brings an archived row back that names no posts with this post alone' do
      described_class.call(post: post_by(author, at: start + 1.minute))
      row = row_of(first_reader)
      row.update!(payload: row.payload.except('post_ids'))
      row.archive!
      later = post_by(author, at: start + 2.minutes)

      described_class.call(post: later)

      back = Notification.find(row.id)
      expect(back).to have_attributes(state: 'queued', group_count: 1)
      expect(back.payload['post_ids']).to eq([later.id])
    end

    # Every reader's own read mark, in one call: the loop over the recipients
    # reads each mark once and asks the database once per row that comes back.
    it 'brings the archived rows of several readers back, each as its own read mark leaves it' do
      first = post_by(author, at: start + 1.minute)
      described_class.call(post: first)
      ConversationParticipant.where(conversation: conversation, user: second_reader)
                             .update_all(last_read_position: first.position)
      rows.find_each(&:archive!)
      later = post_by(author, at: start + 2.minutes)

      returned = described_class.call(post: later).rows

      back = rows.index_by(&:recipient_id).values_at(*readers.map(&:id))
      expect(returned.map(&:id)).to match_array(back.map(&:id))
      expect(back.map { |row| row.payload['post_ids'] }).to eq([[first.id, later.id], [later.id], [first.id, later.id]])
      expect(back.map(&:state)).to all(eq('queued'))
    end
  end

  describe 'a row that is gone' do
    it 'writes a new row when there is none any more' do
      described_class.call(post: post_by(author, at: start + 1.minute))
      old_id = row_of(first_reader).id
      Notification.where(id: old_id).delete_all
      later = post_by(author, at: start + 2.minutes)

      described_class.call(post: later)

      row = row_of(first_reader)
      expect(row.id).not_to eq(old_id)
      expect(row.payload).to eq('first_post_id' => later.id, 'last_post_id' => later.id,
                                'post_ids' => [later.id], 'actor_ids' => [author.id])
    end

    it 'writes a new row when the row goes between the lookup and its lock' do
      described_class.call(post: post_by(author, at: start + 1.minute))
      old_id = row_of(first_reader).id
      expect(Notification.where(id: old_id)).to exist
      allow(Notifications::RowEvents).to receive(:fold!).and_wrap_original do |original, **arguments|
        Notification.where(id: arguments[:notification].id).delete_all if arguments[:notification].id == old_id
        original.call(**arguments)
      end
      later = post_by(author, at: start + 2.minutes)

      returned = described_class.call(post: later).rows

      row = row_of(first_reader)
      expect(row.id).not_to eq(old_id)
      expect(row).to have_attributes(group_count: 1, state: 'queued')
      expect(returned.map(&:id)).to include(row.id)
    end
  end

  describe 'the partial unique index' do
    it 'refuses a second unread in-app row of the same reader and conversation' do
      described_class.call(post: post_by(author, at: start + 1.minute))
      existing = row_of(first_reader)
      expect(existing.state).to eq('queued')
      copy = existing.attributes.except('id', 'created_at', 'updated_at')
                     .merge('dedupe_fingerprint' => 'another-fingerprint')

      expect { Notification.insert!(copy) }.to raise_error(ActiveRecord::RecordNotUnique,
                                                           /index_notifications_one_unread_conversation_row/)
    end

    it 'lets a read row stand beside an unread one' do
      described_class.call(post: post_by(author, at: start + 1.minute))
      existing = row_of(first_reader)
      copy = existing.attributes.except('id', 'created_at', 'updated_at')
                     .merge('dedupe_fingerprint' => 'another-fingerprint', 'state' => 'read')

      expect { Notification.insert!(copy) }.to change(Notification, :count).by(1)
    end
  end
end
