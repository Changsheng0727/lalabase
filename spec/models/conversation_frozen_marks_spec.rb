# frozen_string_literal: true

require 'rails_helper'

# What:  ConversationFrozenMarks, the reads and writes of the mark
#        frozen_at of a conversation: since when nobody reads it.
# Why:   a deactivation writes nothing, so "since when" cannot be worked out
#        later. The mark keeps it, and nothing decides anything by it.
# How:   the people go and come back through the doors the application has (the
#        end of a membership, a deactivation, an erasure, an invitation); the
#        reads run without a tenant as the job runs them, the writes under the
#        tenant of the conversation as the job calls them.
RSpec.describe ConversationFrozenMarks, type: :model do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:ada) { member('Ada', 'Autorin') }
  let(:ben) { member('Ben', 'Leser') }
  let(:conversation) { conversation_with(ada, ben, title: 'Angebot') }

  before do
    Prosopite.pause
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def member(first, last)
    create(:user, first_name: first, last_name: last).tap do |user|
      in_org { create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation), active: true) }
    end
  end

  def conversation_with(*people, title:)
    in_org do
      create(:conversation, organisation: organisation, creator: people.first, title: title).tap do |created|
        people.each { |user| create(:conversation_participant, conversation: created, user: user) }
      end
    end
  end

  def membership_of(user) = Membership.find_by!(user_id: user.id, organisation_id: organisation.id)
  def end_membership(user) = in_org { membership_of(user).destroy! }
  def set_active(user, active) = membership_of(user).update_columns(active: active)
  def erase(user) = User.where(id: user.id).update_all(deleted_at: Time.current)
  def stored(conversation) = ActsAsTenant.without_tenant { Conversation.find(conversation.id) }

  def begun = described_class.begun(limit: 10).map(&:id)
  def ended = described_class.ended(limit: 10).map(&:id)
  def mark!(conversation, at: Time.current) = in_org { ApplicationRecord.transaction { described_class.mark!(conversation, at: at) } }
  def clear!(conversation) = in_org { ApplicationRecord.transaction { described_class.clear!(conversation) } }
  def set_mark(conversation, at) = ActsAsTenant.without_tenant { Conversation.where(id: conversation.id).update_all(frozen_at: at) }

  describe '.begun' do
    it 'hands on no conversation somebody reads' do
      conversation
      end_membership(ben)

      expect(begun).to be_empty
    end

    it 'hands on a conversation nobody reads, by each way the last reader went' do
      removed = conversation_with(ada, title: 'Entfernt')
      deactivated = conversation_with(ben, title: 'Gesperrt')
      cara = member('Cara', 'Chefin')
      erased = conversation_with(cara, title: 'Geloescht')

      end_membership(ada)
      set_active(ben, false)
      erase(cara)

      expect(begun).to contain_exactly(removed.id, deactivated.id, erased.id)
    end

    it 'counts a running invitation as nobody' do
      waiting = conversation_with(ada, title: 'Warte')
      in_org do
        invitation = create(:invitation, organisation: organisation, email: 'neu@example.com', conversation_only: true,
                                         sent_at: 1.hour.ago, inviter: ada)
        create(:conversation_invitation, conversation: waiting, invitation: invitation, sent_at: 1.hour.ago, added_by: ada)
      end
      end_membership(ada)

      expect(begun).to eq([waiting.id])
    end

    it 'hands on no conversation that has the mark already' do
      conversation
      set_active(ada, false)
      set_active(ben, false)
      set_mark(conversation, 1.day.ago)

      expect(begun).to be_empty
    end

    it 'hands on at most the limit, the oldest id first' do
      three = Array.new(3) { |i| conversation_with(ada, title: "Nr. #{i}") }
      set_active(ada, false)

      expect(described_class.begun(limit: 2).map(&:id)).to eq(three.map(&:id).sort.first(2))
    end
  end

  describe '.ended' do
    it 'hands on a marked conversation somebody reads again, and none that nobody reads' do
      conversation
      quiet = conversation_with(ben, title: 'Still')
      set_active(ben, false)
      set_mark(conversation, 1.day.ago)
      set_mark(quiet, 1.day.ago)

      expect(ended).to eq([conversation.id])
    end
  end

  describe '.mark!' do
    it 'sets the time it is given where nobody reads, and moves nothing else' do
      conversation
      at = 2.days.ago.change(usec: 0)
      before = stored(conversation).attributes.slice('updated_at', 'last_post_at')
      set_active(ada, false)
      set_active(ben, false)

      expect(mark!(conversation, at: at)).to be(true)

      expect(stored(conversation).frozen_at).to eq(at)
      expect(stored(conversation).attributes.slice('updated_at', 'last_post_at')).to eq(before)
    end

    it 'keeps the time of a mark that stands' do
      conversation
      set_active(ada, false)
      set_active(ben, false)
      first = 3.days.ago.change(usec: 0)
      set_mark(conversation, first)

      expect(mark!(conversation)).to be(false)
      expect(stored(conversation).frozen_at).to eq(first)
    end

    # The read hands it on, then somebody comes back before the lock: asked again
    # under the lock, the conversation is left as it is.
    it 'asks again under the lock and marks nothing somebody reads' do
      conversation
      set_active(ada, false)
      set_active(ben, false)
      handed_on = described_class.begun(limit: 10).sole
      set_active(ben, true)

      expect(mark!(handed_on)).to be(false)
      expect(stored(conversation).frozen_at).to be_nil
    end

    it 'locks the conversation row before it asks' do
      conversation
      set_active(ada, false)
      set_active(ben, false)

      statements = capture_sql { mark!(conversation) }

      lock = statements.index { |sql| sql.include?('FROM "conversations"') && sql.include?('FOR NO KEY UPDATE') }
      update = statements.index { |sql| sql.match?(/\AUPDATE "conversations" SET "frozen_at"/) }
      expect([lock, update]).to all(be_an(Integer)), statements.join("\n")
      expect(lock).to be < update
    end

    it 'marks nothing for a conversation that is gone' do
      gone = conversation
      in_org { Conversation.find(gone.id).destroy! }

      expect(mark!(gone)).to be(false)
    end
  end

  describe '.clear!' do
    it 'takes the mark away once somebody reads again, and moves nothing else' do
      conversation
      set_mark(conversation, 1.day.ago)
      before = stored(conversation).attributes.slice('updated_at', 'last_post_at')

      expect(clear!(conversation)).to be(true)

      expect(stored(conversation).frozen_at).to be_nil
      expect(stored(conversation).attributes.slice('updated_at', 'last_post_at')).to eq(before)
    end

    it 'locks the conversation row before it asks' do
      conversation
      set_mark(conversation, 1.day.ago)

      statements = capture_sql { clear!(conversation) }

      lock = statements.index { |sql| sql.include?('FROM "conversations"') && sql.include?('FOR NO KEY UPDATE') }
      update = statements.index { |sql| sql.match?(/\AUPDATE "conversations" SET "frozen_at"/) }
      expect([lock, update]).to all(be_an(Integer)), statements.join("\n")
      expect(lock).to be < update
    end

    it 'keeps the mark where nobody reads under the lock' do
      conversation
      set_mark(conversation, 1.day.ago)
      handed_on = described_class.ended(limit: 10).sole
      set_active(ada, false)
      set_active(ben, false)

      expect(clear!(handed_on)).to be(false)
      expect(stored(conversation).frozen_at).to be_present
    end
  end

  # A membership counts in the organisation of the row only: somebody who is
  # deactivated here and active in another organisation reads nothing here.
  describe 'readers deactivated here and active in another organisation' do
    let(:south) { create(:organisation, name: 'Sued AG') }

    before do
      conversation
      [ada, ben].each do |user|
        ActsAsTenant.with_tenant(south) do
          create(:membership, user: user, organisation: south, role: create(:role, organisation: south), active: true)
        end
        set_active(user, false)
      end
    end

    it 'are nobody to .begun' do
      expect(begun).to eq([conversation.id])
    end

    it 'are nobody to .ended' do
      set_mark(conversation, 1.day.ago)

      expect(ended).to be_empty
    end

    it 'are nobody to .mark!, asked under the lock' do
      expect(mark!(conversation)).to be(true)
      expect(stored(conversation).frozen_at).to be_present
    end
  end
end
