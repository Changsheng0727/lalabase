# frozen_string_literal: true

require 'rails_helper'

# What:  the pages of a conversation's posts (Conversations::Timeline): in the
#        order of the conversation, cut by a position, each post on one page.
# Why:   the order of a conversation is the position its counter hands out
#        (Conversation.take_post_position!), and every reader uses it: the
#        writer, the pages, the read mark. A page cut by a time or a page number
#        would lose or repeat a post at its boundary when two posts share an
#        instant, when a clock runs behind, or when a post arrives while
#        somebody pages.
RSpec.describe Conversations::Timeline, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member }
  let(:reader) { member }
  let(:outsider) { member }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord GmbH') }
  let(:instant) { Time.zone.local(2026, 11, 30, 9, 0, 0) }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    Prosopite.resume
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member
    create(:user).tap do |user|
      create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    end
  end

  # Setup: posts written one after the other, each at the time given.
  def write(count, at: instant, as: author)
    Prosopite.pause do
      Array.new(count) do |index|
        travel_to(at.respond_to?(:call) ? at.call(index) : at)
        result = Actors::PostToConversation.call(conversation: conversation, params: { body: "Stand #{index + 1}" },
                                                 current_user: as)
        raise "post failed: #{result.errors.inspect}" unless result.success?

        result.resource
      end
    end
  end

  def page(as: reader, **cursor)
    described_class.call(conversation: conversation, user: as, **cursor)
  end

  def positions(page) = page.items.map(&:position)

  describe 'the order' do
    it 'is the position, for posts of one instant' do
      posts = write(4)
      expect(posts.map(&:created_at).uniq).to eq([instant])

      expect(page.items.map(&:id)).to eq(posts.map(&:id))
      expect(positions(page)).to eq([1, 2, 3, 4])
    end

    it 'is the position, where each post is stamped earlier than the one before' do
      posts = write(4, at: ->(index) { instant - index.minutes })
      expect(posts.map(&:created_at)).to eq(posts.map(&:created_at).sort.reverse)

      expect(page.items.map(&:id)).to eq(posts.map(&:id))
    end
  end

  describe 'page boundaries' do
    # Seven posts of one instant, three to a page: each post on exactly one page.
    it 'puts every post of one instant on exactly one page' do
      posts = write(7)

      newest = page(limit: 3)
      middle = page(limit: 3, before: newest.first_position)
      oldest = page(limit: 3, before: middle.first_position)

      expect([oldest, middle, newest].map { |each| positions(each) }).to eq([[1], [2, 3, 4], [5, 6, 7]])
      expect([oldest, middle, newest].flat_map { |each| each.items.map(&:id) }).to eq(posts.map(&:id))
      expect([newest.older?, middle.older?, oldest.older?]).to eq([true, true, false])
      expect([newest.newer?, middle.newer?, oldest.newer?]).to eq([false, true, true])
    end

    it 'says there is nothing older when the last page is exactly full' do
      write(6)

      newest = page(limit: 3)
      oldest = page(limit: 3, before: newest.first_position)

      expect(positions(oldest)).to eq([1, 2, 3])
      expect(oldest.older?).to be false
      expect(page(limit: 3, before: oldest.first_position).items).to eq([])
    end

    it 'keeps the older pages where they were when a post arrives while somebody pages' do
      write(7)
      newest = page(limit: 3)

      arrived = write(2, at: instant - 1.hour).map(&:position)
      middle = page(limit: 3, before: newest.first_position)

      expect(arrived).to eq([8, 9])
      expect(positions(middle)).to eq([2, 3, 4])
    end

    it 'reads what came since a position, oldest first, and says whether more stands behind it' do
      write(7)

      expect(positions(page(after: 5))).to eq([6, 7])
      expect(page(after: 5).newer?).to be false
      first = page(after: 2, limit: 2)
      expect(positions(first)).to eq([3, 4])
      expect(first.newer?).to be true
      expect(positions(page(after: first.last_position, limit: 10))).to eq([5, 6, 7])
      expect(page(after: 7).items).to eq([])
      expect(positions(page(after: 0, limit: 2))).to eq([1, 2])
    end

    it 'takes thirty posts by default and at most a hundred' do
      write(32)

      expect(page.items.size).to eq(described_class::DEFAULT_LIMIT)
      expect(positions(page).first).to eq(3)
      expect(page(limit: 0).items.size).to eq(described_class::DEFAULT_LIMIT)
      expect(described_class.new(conversation: conversation, user: reader, limit: 5000).instance_variable_get(:@limit))
        .to eq(described_class::MAX_LIMIT)
    end
  end

  describe 'who reads' do
    it 'gives a participant the posts and somebody else an empty page' do
      write(3)

      expect(positions(page(as: reader))).to eq([1, 2, 3])
      expect(page(as: outsider).items).to eq([])
      expect(page(as: outsider, after: 0).items).to eq([])
    end

    it 'gives nothing after the participation ended' do
      write(3)
      ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id).delete_all

      expect(page(as: reader).items).to eq([])
    end

    # Nothing inside a conversation is hidden from somebody who reads it: a post
    # written while the reader's membership was not active stands at its
    # position once they read again, and the pages do not step over it.
    it 'shows a post from a time without membership at its position' do
      # A third person, so the conversation is not alone while the reader is away.
      Prosopite.pause { create(:conversation_participant, conversation: conversation, user: member) }
      write(2)
      membership = Membership.find_by!(user_id: reader.id, organisation_id: organisation.id)
      membership.update!(active: false)
      missed = write(1).first
      expect(page(as: User.find(reader.id)).items).to eq([])
      membership.update!(active: true)
      write(2)

      again = User.find(reader.id)
      expect(positions(page(as: again))).to eq([1, 2, 3, 4, 5])
      expect(page(as: again, limit: 2, before: 4).items.last.id).to eq(missed.id)
      expect(Notification.find_by!(notifiable: conversation, recipient_id: reader.id).payload['post_ids'])
        .not_to include(missed.id)
    end
  end

  describe 'a cursor' do
    before { write(3) }

    it 'takes a position as a number or as digits' do
      expect(positions(page(before: '3'))).to eq([1, 2])
      expect(positions(page(after: '1'))).to eq([2, 3])
      expect(positions(page(before: nil, after: ''))).to eq([1, 2, 3])
    end

    it 'refuses anything that is no position, and both cursors at once' do
      ['abc', '-1', '1.5', '1 OR 1=1', ' 2', (2**63).to_s, -3, 2.0, [1], { a: 1 }].each do |value|
        expect { page(before: value) }.to raise_error(described_class::InvalidCursor), "accepted #{value.inspect}"
        expect { page(after: value) }.to raise_error(described_class::InvalidCursor), "accepted #{value.inspect}"
      end
      expect { page(before: 3, after: 1) }.to raise_error(described_class::InvalidCursor)
    end
  end

  # The page is drawn with the author and the text of each post: both come with
  # the page (Prosopite raises on a read per post).
  it 'loads the authors and the texts with the page' do
    write(3)
    write(2, as: reader)

    drawn = page.items.map { |post| [post.user.full_name, post.content.to_plain_text] }

    expect(drawn.size).to eq(5)
    expect(drawn.map(&:last)).to eq(['Stand 1', 'Stand 2', 'Stand 3', 'Stand 1', 'Stand 2'])
  end

  # The end of a membership changes the people of a conversation: an answer that
  # brings its entry draws them again. Its sentence names one person, so it is no
  # event of "+ Person".
  describe 'the events after which the people are drawn again' do
    it 'counts the end of a membership among them, and not among the events of "+ Person"' do
      expect(described_class::AUDIENCE_EVENTS).to include('membership_ended')
      expect(described_class::PEOPLE_EVENTS).not_to include('membership_ended')
    end
  end
end
