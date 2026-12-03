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
#        A review then found the rule asked at the subscription only: a tab
#        left open in the background, or a client that ignored the 404 of its
#        next question, kept hearing every signal after the participation, the
#        membership or the session had ended. The channel asks for every signal.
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

  it 'rejects a connection whose session was signed out elsewhere since it was made' do
    connected_as = User.find(ben.id)
    ben.end_sessions_everywhere!

    listen_as(connected_as, conversation_id: conversation.id)

    expect(subscription).to be_rejected
  end

  # The handler a subscription gave its stream: what happens to a signal.
  describe 'every signal' do
    let(:signal) { '<turbo-stream action="replace" target="conversation_live_signal"></turbo-stream>' }
    let(:stream) { Conversations::LiveSignal.stream(conversation.id) }

    # The stream_from of the test case (ActionCable::Channel::ChannelStub)
    # keeps the name of a stream and drops its block; this one keeps both.
    def handler_of(user)
      handlers = {}
      allow(described_class).to receive(:new).and_wrap_original do |original, *args|
        original.call(*args).tap do |channel|
          allow(channel).to receive(:stream_from) do |name, &block|
            channel.streams << name
            handlers[name] = block
          end
        end
      end
      listen_as(user, conversation_id: conversation.id)
      handlers.fetch(stream)
    end

    # As the cable adapter hands it over: JSON, as Turbo broadcast it.
    def deliver(handler)
      Prosopite.pause { handler.call(ActiveSupport::JSON.encode(signal)) }
    end

    # Switched on for the instance, the channel asks no organisation: not when the page
    # subscribes, not for a signal.
    it 'reads no organisation while the variable switches every organisation on' do
      statements = capture_sql do
        handler = handler_of(ben)
        2.times { deliver(handler) }
      end

      expect(transmissions.size).to eq(2)
      expect(statements.grep(/FROM "organisations"/)).to eq([])
    end

    it 'is passed on, as it was broadcast, while the person reads the conversation' do
      handler = handler_of(ben)

      2.times { deliver(handler) }

      expect(transmissions).to eq([signal, signal])
      expect(subscription).to have_stream_from(stream)
    end

    {
      'the participation ended' => lambda { |conversation, ben, _organisation|
        ActsAsTenant.with_tenant(conversation.organisation) do
          ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all
        end
      },
      'the membership was deactivated' => lambda { |_conversation, ben, organisation|
        Membership.where(user_id: ben.id, organisation_id: organisation.id).update_all(active: false)
      },
      'the session was signed out elsewhere' => ->(_conversation, ben, _organisation) { ben.end_sessions_everywhere! },
      'conversations were switched off' => ->(*) { switch_conversations(on: false) }
    }.each do |change, apply|
      it "stops once #{change}, and passes nothing more on" do
        handler = handler_of(ben)
        deliver(handler)

        instance_exec(conversation, ben, organisation, &apply)
        2.times { deliver(handler) }

        expect(transmissions).to eq([signal])
        expect(subscription).not_to have_stream_from(stream)
      end
    end

    # The switch of one organisation, the variable unset: the channel streams a conversation
    # of an organisation that is on, rejects one of an organisation that is off, and stops
    # once the organisation is switched off between two signals.
    context 'the switch of one organisation, the variable unset' do
      let(:other) { create(:organisation, name: 'Zeta GmbH') }
      let(:other_conversation) do
        Prosopite.pause do
          ActsAsTenant.with_tenant(other) do
            other_role = create(:role, organisation: other, title: Role::ACCOUNT_ADMIN_TITLE)
            create(:membership, user: ada, organisation: other, role: other_role, active: true)
            create(:membership, user: ben, organisation: other, role: other_role, active: true)
            result = Actors::StartConversation.call(organisation: other, current_user: ada,
                                                    params: { body: 'Guten Abend', recipient_ids: [ben.id] })
            result.success? ? result.resource : raise(result.errors.to_s)
          end
        end
      end

      before do
        switch_conversations(on: false)
        organisation.update!(conversations_enabled: true)
      end

      it 'streams a conversation of the organisation that is on and rejects one of an organisation that is off' do
        listen_as(ben, conversation_id: conversation.id)
        expect(subscription).to be_confirmed
        expect(subscription).to have_stream_from(stream)

        listen_as(ben, conversation_id: other_conversation.id)
        expect(subscription).to be_rejected
      end

      it 'streams a conversation of the organisation that is on to a person who is in one that is off as well' do
        other_conversation

        listen_as(ben, conversation_id: conversation.id)
        expect(subscription).to be_confirmed
        expect(subscription).to have_stream_from(stream)

        listen_as(ben, conversation_id: other_conversation.id)
        expect(subscription).to be_rejected
      end

      it 'stops once the organisation is switched off, and passes nothing more on' do
        handler = handler_of(ben)
        deliver(handler)

        organisation.update!(conversations_enabled: false)
        2.times { deliver(handler) }

        expect(transmissions).to eq([signal])
        expect(subscription).not_to have_stream_from(stream)
      end
    end
  end
end
