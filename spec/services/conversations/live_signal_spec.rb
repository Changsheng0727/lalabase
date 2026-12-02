# frozen_string_literal: true

require 'rails_helper'

# What:  what travels on the stream of a conversation
#        (Conversations::LiveSignal): one hidden element with an opaque stamp,
#        after a post committed. Never a text, a title, a name, the id of a
#        post, a position or a count.
# Why:   a stream reaches every page that subscribed. The channel asks the
#        read rule for every signal, but a signal is still the one thing that
#        travels without a request of the reader. So the stream may only say
#        "something came"; the page asks for the rest through the read rule. This file reads the
#        whole payload, for a conversation that has a title, a text and people.
#        It is sent after the commit: neither a failed transport nor, in
#        production, a signal that cannot be drawn may turn the written post
#        into "not sent".
#        Who may hear the stream is Conversations::LiveChannel's question
#        (spec/channels/conversations/live_channel_spec.rb).
RSpec.describe Conversations::LiveSignal, :ci_guard, :conversations_on, type: :service do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:ada) { member('Ada', 'Autorin') }
  let(:ben) { member('Ben', 'Leser') }
  let(:title) { 'Budget-Giraffe' }
  let(:text) { 'Vertraulich-Okapi: das Angebot steht.' }
  let(:conversation) do
    Prosopite.pause do
      Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                     params: { title: title, body: text, recipient_ids: [ben.id] }).resource
    end
  end

  before do
    ActsAsTenant.current_tenant = organisation
    ActionCable.server.pubsub.clear
  end

  after { ActsAsTenant.current_tenant = nil }

  def member(first_name, last_name)
    create(:user, first_name: first_name, last_name: last_name).tap do |user|
      create(:membership, user: user, organisation: organisation, active: true,
                          role: Role.find_by(organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) ||
                                create(:admin_role, organisation: organisation))
    end
  end

  def sent(to = conversation)
    ActionCable.server.pubsub.broadcasts(described_class.stream(to.id)).map { |payload| JSON.parse(payload) }
  end

  def post_by(author, body = 'Neuer Stand: 40.000 Euro.')
    result = Prosopite.pause do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                      current_user: author)
    end
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  describe 'what a post sends' do
    it 'replaces the one signal element with a stamp, and sends nothing else' do
      conversation
      ActionCable.server.pubsub.clear

      written = post_by(ben)

      expect(sent.size).to eq(1)
      stream = Nokogiri::HTML.fragment(sent.first)
      action = stream.at_css('turbo-stream')
      expect(action.to_h).to eq('action' => 'replace', 'target' => described_class::SIGNAL_ID)
      element = Nokogiri::HTML.fragment(action.at_css('template').inner_html).children.select(&:element?)
      expect(element.size).to eq(1)
      expect(element.first.to_h).to eq(
        'id' => described_class::SIGNAL_ID, 'hidden' => '', 'data-conversation-live-target' => 'signal',
        'data-stamp' => described_class.stamp(conversation_id: conversation.id, position: written.position)
      )
      expect(element.first.text.strip).to eq('')
    end

    it 'carries no title, no text, no name and no id of anything' do
      conversation
      ActionCable.server.pubsub.clear
      written = post_by(ben)

      payload = sent.first
      [title, 'Okapi', '40.000', 'Neuer Stand', 'Ben', 'Leser', 'Ada', 'Nord GmbH',
       written.id, conversation.id, ben.id, ada.id, organisation.id].each do |secret|
        expect(payload).not_to include(secret), "the signal carries #{secret}"
      end
      # No position and no count either: the only digits are those of the stamp.
      stamp = described_class.stamp(conversation_id: conversation.id, position: written.position)
      expect(payload.sub(stamp, '')).not_to match(/\d/)
    end

    it 'sends on the stream of this conversation only' do
      other = Prosopite.pause do
        Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                       params: { body: 'Anderswo', recipient_ids: [ben.id] }).resource
      end
      conversation
      ActionCable.server.pubsub.clear

      post_by(ben)

      expect(sent(conversation).size).to eq(1)
      expect(sent(other)).to eq([])
    end

    it 'sends nothing for a post that was refused' do
      conversation
      ActionCable.server.pubsub.clear

      result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: '  ' },
                                               current_user: ben)

      expect(result).not_to be_success
      expect(sent).to eq([])
    end

    # The signal belongs to the commit: a post whose transaction rolls back was
    # never there, and no page may be told of it.
    it 'sends nothing for a post whose transaction rolls back', :real_transactions do
      conversation
      ActionCable.server.pubsub.clear

      Conversation.transaction do
        Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Doch nicht' },
                                        current_user: ben)
        raise ActiveRecord::Rollback
      end

      expect(sent).to eq([])
      expect(ConversationPost.where(conversation_id: conversation.id).count).to eq(1)
    end

    it 'sends nothing while conversations are switched off' do
      conversation
      ActionCable.server.pubsub.clear
      switch_conversations(on: false)

      post_by(ben)

      expect(sent).to eq([])
    end

    # The switch of one organisation, the variable unset: a post sends its signal while
    # conversations are on in the conversation's organisation, and nothing once it is off.
    it 'sends for an organisation that is switched on and nothing for one switched off, the variable unset' do
      conversation
      ActionCable.server.pubsub.clear
      switch_conversations(on: false)
      organisation.update!(conversations_enabled: true)

      written = post_by(ben)
      expect(sent.size).to eq(1)
      expect(sent.first).to include(described_class.stamp(conversation_id: conversation.id, position: written.position))

      organisation.update!(conversations_enabled: false)
      ActionCable.server.pubsub.clear
      post_by(ben, 'Noch ein Stand.')

      expect(sent).to eq([])
      expect(ConversationPost.where(conversation_id: conversation.id).count).to eq(3)
    end

    it 'asks the organisation it is handed and reads no row for it' do
      switch_conversations(on: false)
      on = build(:organisation, :conversations_enabled)
      off = build(:organisation)
      id = SecureRandom.uuid

      statements = capture_sql do
        described_class.call(conversation_id: id, position: 1, organisation: on)
        described_class.call(conversation_id: id, position: 2, organisation: off)
      end

      expect(statements).to eq([])
      expect(ActionCable.server.pubsub.broadcasts(described_class.stream(id)).size).to eq(1)
      expect { described_class.call(conversation_id: id, position: 3) }.to raise_error(ArgumentError, /organisation/)
    end

    # The signal is sent after the commit, inside the request of the reply. A
    # cable adapter that fails there (Redis gone) raised into the actor: the
    # reply was written and came back "not sent", and the author sent it again.
    it 'reports a transport that fails and never raises it: the post is written and answered as sent' do
      conversation
      allow(ActionCable.server).to receive(:broadcast).and_raise(Errno::ECONNREFUSED)
      allow(Rails.error).to receive(:report)

      result = Prosopite.pause do
        Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                        params: { body: 'Trotzdem geschrieben' }, current_user: ben)
      end

      expect(result).to be_success
      expect(ConversationPost.where(conversation_id: conversation.id).count).to eq(2)
      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(Errno::ECONNREFUSED), hash_including(handled: true, source: 'conversations.live_signal'))
    end

    it 'raises a signal that cannot be drawn outside production: that is a bug, not a transport' do
      allow(ApplicationController).to receive(:render).and_raise(ArgumentError, 'broken partial')

      expect { described_class.call(conversation_id: SecureRandom.uuid, position: 1, organisation: organisation) }
        .to raise_error(ArgumentError, 'broken partial')
    end

    # Finding (review of #295): the signal was drawn outside the rescue, so in
    # production a partial that failed to render still reached the actor after
    # the commit, and the written reply came back "not sent".
    it 'reports a signal that cannot be drawn in production, sends nothing, and the post is answered as sent' do
      conversation
      ActionCable.server.pubsub.clear
      allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)
      allow(ApplicationController).to receive(:render).and_wrap_original do |original, *args, **options|
        raise ArgumentError, 'broken partial' if options[:partial] == 'organisations/conversations/live_signal'

        original.call(*args, **options)
      end
      allow(Rails.error).to receive(:report)

      result = Prosopite.pause do
        Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                        params: { body: 'Trotzdem geschrieben' }, current_user: ben)
      end

      expect(result).to be_success
      expect(ConversationPost.where(conversation_id: conversation.id).count).to eq(2)
      expect(sent).to eq([])
      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(ArgumentError), hash_including(handled: true, source: 'conversations.live_signal'))
    end
  end

  describe 'the stamp' do
    let(:id) { SecureRandom.uuid }

    it 'is the same for the same conversation and position, and another for another' do
      first = described_class.stamp(conversation_id: id, position: 3)

      expect(described_class.stamp(conversation_id: id, position: 3)).to eq(first)
      expect(described_class.stamp(conversation_id: id, position: '3')).to eq(first)
      expect(described_class.stamp(conversation_id: id, position: 4)).not_to eq(first)
      expect(described_class.stamp(conversation_id: SecureRandom.uuid, position: 3)).not_to eq(first)
      expect(described_class.stamp(conversation_id: id, position: nil))
        .to eq(described_class.stamp(conversation_id: id, position: 0))
    end

    it 'is opaque: a keyed digest that shows neither the conversation nor the position' do
      stamp = described_class.stamp(conversation_id: id, position: 12_345)

      expect(stamp).to match(/\A\h{#{described_class::STAMP_LENGTH}}\z/)
      expect(stamp).not_to include('12345')
      expect(stamp).not_to include(id.delete('-').first(8))
      expect(stamp).not_to eq(Digest::SHA256.hexdigest("#{id}:12345").first(described_class::STAMP_LENGTH))
    end
  end

  it 'names the stream by the conversation' do
    expect(described_class.stream('abc')).to eq('conversation:abc:live')
  end
end
