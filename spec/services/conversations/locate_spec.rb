# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::Locate, the one way the inbox above the organisations finds the
#       organisation of a conversation it was asked for (?conversation=<id>).
# Why:  that page has no organisation, and a conversation is read through its rule alone
#       (Conversation.visible_to). Pinned: the answer is the organisation in which the person
#       reads it, and nil for every other id alike (another person's, one the person left,
#       a deactivated membership, unknown, malformed); each organisation is asked under its
#       own tenant, and no read lifts the tenant.
RSpec.describe Conversations::Locate, :ci_guard do
  let(:user) { create(:user) }
  let(:colleague) { create(:user) }
  let(:north) { create(:organisation, name: 'Nordwind GmbH') }
  let(:south) { create(:organisation, name: 'Suedhang AG') }

  before do
    Prosopite.pause do
      [north, south].each do |organisation|
        ActsAsTenant.with_tenant(organisation) { create(:membership, user: user, organisation: organisation, active: true) }
      end
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def conversation_in(organisation, recipient: user, author: colleague)
    Prosopite.pause { conversation_notification_row(organisation: organisation, recipient: recipient, author: author).last }
  end

  it 'answers the organisation in which the person reads the conversation' do
    conversation = conversation_in(south)

    expect(described_class.call(user: user, id: conversation.id)).to eq(south)
    expect(described_class.call(user: user, id: conversation.id.upcase)).to eq(south)
  end

  it 'answers nil for a conversation of somebody else, after it found the own one' do
    own = conversation_in(south)
    theirs = conversation_in(south, recipient: colleague)
    expect(described_class.call(user: user, id: own.id)).to eq(south)
    expect(described_class.call(user: colleague, id: theirs.id)).to eq(south)

    expect(described_class.call(user: user, id: theirs.id)).to be_nil
  end

  it 'answers nil once the participation ended or the membership was deactivated' do
    conversation = conversation_in(south)
    expect(described_class.call(user: user, id: conversation.id)).to eq(south)

    Membership.find_by(user: user, organisation: south).update!(active: false)
    expect(described_class.call(user: user, id: conversation.id)).to be_nil

    Membership.find_by(user: user, organisation: south).update!(active: true)
    expect(described_class.call(user: user, id: conversation.id)).to eq(south)
    ActsAsTenant.with_tenant(south) do
      ConversationParticipant.where(conversation_id: conversation.id, user_id: user.id).delete_all
    end
    expect(described_class.call(user: user, id: conversation.id)).to be_nil
  end

  it 'answers nil for an unknown, a malformed and a missing id, and for nobody' do
    conversation = conversation_in(north)
    expect(described_class.call(user: user, id: conversation.id)).to eq(north)

    [SecureRandom.uuid, 'not-an-id', '', nil, [conversation.id], { id: conversation.id }].each do |id|
      expect(described_class.call(user: user, id: id)).to be_nil, id.inspect
    end
    expect(described_class.call(user: nil, id: conversation.id)).to be_nil
  end

  it 'asks each organisation under its own tenant and never lifts the tenant' do
    conversation = conversation_in(south)
    tenants = []
    sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      tenants << ActsAsTenant.current_tenant if payload[:sql].include?('FROM "conversations"')
    end
    allow(ActsAsTenant).to receive(:without_tenant).and_call_original

    expect(described_class.call(user: user, id: conversation.id)).to eq(south)

    expect(tenants).to eq([north, south])
    expect(ActsAsTenant).not_to have_received(:without_tenant)
    expect(ActsAsTenant.current_tenant).to be_nil
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end
end
