# frozen_string_literal: true

# The live signal of a conversation: tells the pages that show it that
# something was posted, and nothing about what.
#
# After a post commits, one hidden element on the stream of the conversation is
# replaced by the same element with a new stamp. The stamp is opaque: a keyed
# digest of the conversation and the position of its newest post, so it says
# neither how many posts there are nor which one came. No text, no title, no
# name and no id of a post travels. A page compares the stamp with the stamp of
# what it shows (the conversation-live controller) and asks for what came since
# through the door it already has (timeline?after=), where the read rule is
# asked again: a person whose participation ended while their page was open
# still gets the signal, and their request the 404 of a conversation that does
# not exist.
#
# THE ONE OWNER of a broadcast about a conversation. It names none of the three
# models and reads no row, so it has nothing to send but what it is handed: an
# id and a position. spec/architecture/conversation_visibility_guard_spec.rb
# refuses a broadcast in every other file of the conversations, and
# spec/services/conversations/live_signal_spec.rb reads what this one sends.
#
# A door like the others: nothing is sent while conversations are switched off.
#
# Entry point: call
module Conversations
  class LiveSignal
    # The element a signal replaces, and the element that holds the stamp of
    # what a page shows (organisations/conversations/_live_signal, _live_drawn).
    SIGNAL_ID = 'conversation_live_signal'
    DRAWN_ID = 'conversation_live_drawn'
    # Hex characters of a stamp: 96 bits, enough to tell two states apart.
    STAMP_LENGTH = 24

    def self.call(conversation_id:, position:)
      new(conversation_id: conversation_id, position: position).call
    end

    # The stream the pages of one conversation listen on. Built here and nowhere
    # else; Turbo signs the name a page subscribes with.
    def self.stream(conversation_id)
      "conversation:#{conversation_id}:live"
    end

    # The stamp of a conversation whose newest post stands at `position` (for a
    # page: the newest post it shows).
    def self.stamp(conversation_id:, position:)
      OpenSSL::HMAC.hexdigest('SHA256', stamp_key, "#{conversation_id}:#{position.to_i}").first(STAMP_LENGTH)
    end

    def self.stamp_key
      @stamp_key ||= Rails.application.key_generator.generate_key('conversations/live_signal/stamp', 32)
    end
    private_class_method :stamp_key

    def initialize(conversation_id:, position:)
      @conversation_id = conversation_id
      @position = position
    end

    def call
      return unless Conversations.enabled?

      Turbo::StreamsChannel.broadcast_replace_to(
        self.class.stream(@conversation_id),
        target: SIGNAL_ID,
        partial: 'organisations/conversations/live_signal',
        locals: { stamp: self.class.stamp(conversation_id: @conversation_id, position: @position) }
      )
    end
  end
end
