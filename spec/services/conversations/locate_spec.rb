# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::Locate, the one way the inbox above the organisations finds the
#       organisation of a conversation it was asked for (?conversation=<id>).
# Why:  that page has no organisation, and a conversation is read through its rule alone
#       (Conversation.visible_to). Pinned: the answer is the organisation in which the person
#       reads it, and nil for every other id alike (another person's, one the person left,
#       a deactivated membership, unknown, malformed); each organisation is asked under its
#       own tenant, and no read goes without one.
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

  # A token door looks a conversation up within the reach of its token
  # (Api::V1::ConversationsController::Door): only the organisations the token reaches
  # with every project are searched, so a conversation in any other is not looked for.
  describe 'the reach of a token (reach:)' do
    let(:west) { create(:organisation, name: 'Westufer KG') }
    let(:project) { ActsAsTenant.with_tenant(south) { create(:project, organisation: south) } }
    # North with every project, south with one project, west not at all.
    let(:reach) { PersonalAccessToken::Reach.new(project_ids_by_organisation: { north.id => nil, south.id => [project.id] }) }

    before do
      Prosopite.pause do
        ActsAsTenant.with_tenant(west) { create(:membership, user: user, organisation: west, active: true) }
      end
    end

    # What the lookup found, loaded and searched.
    def observed(id, **)
      found = loaded = nil
      searched = organisation_ids_searched_for_conversations do
        loaded = organisation_ids_loaded { found = described_class.call(user: user, id: id, **) }
      end
      [found, loaded, searched]
    end

    it 'finds a conversation in an organisation the token reaches with every project' do
      conversation = conversation_in(north)

      expect(observed(conversation.id, reach: reach)).to eq([north, [north.id], [north.id]])
    end

    it 'does not look for a conversation in an organisation the token reaches with one project or not at all' do
      in_south = conversation_in(south)
      in_west = conversation_in(west)

      Prosopite.pause do
        [in_south, in_west].each do |conversation|
          expect(observed(conversation.id, reach: reach)).to eq([nil, [north.id], [north.id]]), conversation.organisation_id
        end
      end
      # The counterpart: without a reach the same person finds both.
      expect(described_class.call(user: user, id: in_south.id)).to eq(south)
      expect(described_class.call(user: user, id: in_west.id)).to eq(west)
    end

    it 'searches nothing for a reach that holds no organisation with every project' do
      conversation = conversation_in(south)
      nothing = PersonalAccessToken::Reach.new(project_ids_by_organisation: { south.id => [project.id] })

      expect(observed(conversation.id, reach: nothing)).to eq([nil, [], []])
      expect(observed(conversation.id, reach: PersonalAccessToken::Reach.new(project_ids_by_organisation: {}))).to eq([nil, [], []])
    end

    it 'still asks for the active membership inside the reach' do
      conversation = conversation_in(north)
      expect(described_class.call(user: user, id: conversation.id, reach: reach)).to eq(north)

      Membership.find_by(user: user, organisation: north).update!(active: false)

      expect(observed(conversation.id, reach: reach)).to eq([nil, [], []])
    end

    it 'searches every active organisation without a reach, as before' do
      conversation = conversation_in(west)

      expect(observed(conversation.id)).to eq([west, [north.id, south.id, west.id], [north.id, south.id, west.id]])
      expect(observed(conversation.id, reach: nil).last).to eq([north.id, south.id, west.id])
    end
  end

  it 'asks each organisation under its own tenant and never lifts the tenant' do
    conversation = conversation_in(south)
    tenants = []
    sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      tenants << ActsAsTenant.current_tenant if payload[:sql].include?('FROM "conversations"')
    end

    expect(described_class.call(user: user, id: conversation.id)).to eq(south)

    # A lifted tenant would read with none, and across organisations.
    expect(tenants).to eq([north, south])
    expect(ActsAsTenant.current_tenant).to be_nil
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end
end
