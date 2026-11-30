# frozen_string_literal: true

require 'rails_helper'

# What:  who may listen to the live signal of a conversation
#        (Conversations::LiveChannel): a person the read rule lets read it,
#        while conversations are switched on, and nobody else.
# Why:   until 2026-11-30 a page subscribed with a stream name signed by Turbo,
#        which Turbo::StreamsChannel checked for its signature alone. The name
#        never expired and asked no rule: whoever had copied it from a page
#        (a participant who left, a member deactivated since) could listen to
#        the conversation for good and learn when and how often its people
#        write. Now the page names the conversation, and the channel asks.
RSpec.describe Conversations::LiveChannel, :ci_guard, :conversations_on, type: :channel do
  let(:organisation) { create(:organisation) }
  let(:role) do
    ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  end
  let(:ada) { member('Ada') }
  let(:ben) { member('Ben') }
  # Written inside the tenant; every subscription below runs without one, as a
  # cable connection does.
  let!(:conversation) do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                                params: { body: 'Guten Morgen', recipient_ids: [ben.id] })
        result.success? ? result.resource : raise(result.errors.to_s)
      end
    end
  end

  def member(first_name, of: organisation)
    ActsAsTenant.with_tenant(of) do
      create(:user, first_name: first_name).tap do |user|
        create(:membership, user: user, organisation: of, role: of == organisation ? role : create(:role, organisation: of),
                            active: true)
      end
    end
  end

  def listen_as(user, **params)
    stub_connection current_user: user
    subscribe(**params)
  end

  it 'streams the signal of the conversation to a person who takes part in it' do
    listen_as(ben, conversation_id: conversation.id)

    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_from(Conversations::LiveSignal.stream(conversation.id))
  end

  it 'streams under the id as the database spells it, however the page wrote it' do
    listen_as(ben, conversation_id: conversation.id.upcase)

    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_from(Conversations::LiveSignal.stream(conversation.id))
  end

  it 'rejects a member of the organisation who does not take part' do
    listen_as(member('Cleo'), conversation_id: conversation.id)

    expect(subscription).to be_rejected
  end

  it 'rejects a person whose participation ended, whatever their page kept' do
    ActsAsTenant.with_tenant(organisation) do
      ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all
    end
    expect(ActsAsTenant.current_tenant).to be_nil

    listen_as(ben, conversation_id: conversation.id)

    expect(subscription).to be_rejected
  end

  it 'rejects a participant whose membership was deactivated' do
    Membership.where(user_id: ben.id, organisation_id: organisation.id).update_all(active: false)

    listen_as(ben, conversation_id: conversation.id)

    expect(subscription).to be_rejected
  end

  it 'rejects a person of another organisation' do
    listen_as(member('Dana', of: create(:organisation)), conversation_id: conversation.id)

    expect(subscription).to be_rejected
  end

  it 'rejects an address that names no conversation it can read' do
    # One example, several subscriptions: the same lookup again is no N+1.
    Prosopite.pause do
      aggregate_failures do
        [nil, '', 'abc', SecureRandom.uuid, [conversation.id], { id: conversation.id }].each do |value|
          listen_as(ben, conversation_id: value)
          expect(subscription).to be_rejected, "accepted: #{value.inspect}"
        end
      end
    end
  end

  # The old door: a name signed by Turbo opens nothing here, and no page hands
  # one out any more (spec/requests/organisations/conversations_spec.rb).
  it 'takes no signed stream name in place of the conversation' do
    listen_as(member('Cleo'), signed_stream_name: Turbo::StreamsChannel.signed_stream_name(
      Conversations::LiveSignal.stream(conversation.id)
    ))

    expect(subscription).to be_rejected
  end

  it 'rejects every subscription while conversations are switched off' do
    switch_conversations(on: false)

    listen_as(ben, conversation_id: conversation.id)

    expect(subscription).to be_rejected
  end
end
