# frozen_string_literal: true

# The live signal of a conversation: tells the pages that show it that
# something was posted, and nothing about what.
#
# After a post commits, one hidden element on the stream of the conversation is
# replaced by the same element with a new stamp. The stamp is opaque: a keyed
# digest of the conversation and the position of its newest post, so it says
# neither how many posts there are nor which one came. No text, no title, no
# name and no id of a post travels. A page compares the stamp with the stamp of
# what it shows (the stamp of its newest post, the conversation-live controller)
# and asks for what came since through the door it already has
# (timeline?after=), where the read rule is asked again.
#
# Who hears the stream is Conversations::LiveChannel's question: it passes a
# signal on only to a person the read rule lets read the conversation, asked
# when the page subscribes and again for every signal.
#
# THE ONE OWNER of a broadcast about a conversation. It names none of the three
# models and reads no row, so it has nothing to send but what it is handed: an
# id and a position, and the organisation of the conversation, whose switch it
# asks. spec/architecture/conversation_visibility_guard_spec.rb
# refuses a broadcast in every other file of the conversations, and
# spec/services/conversations/live_signal_spec.rb reads what this one sends.
#
# A door like the others: nothing is sent while conversations are switched off
# in the organisation of the conversation (Conversations.enabled_in?: the
# instance switch, else the organisation's own).
#
# Entry point: call
module Conversations
  class LiveSignal
    # The element a signal replaces (organisations/conversations/_live_signal).
    # What a page shows is stamped on its posts (_post), not on an element of
    # its own: the page's newest post is its stamp, whatever answer drew it.
    SIGNAL_ID = 'conversation_live_signal'
    # Hex characters of a stamp: 96 bits, enough to tell two states apart.
    STAMP_LENGTH = 24

    # The organisation is required: a caller that forgot it would send for an
    # organisation that is switched off.
    def self.call(conversation_id:, position:, organisation:)
      new(conversation_id: conversation_id, position: position, organisation: organisation).call
    end

    # The stream the pages of one conversation listen on. Built here and nowhere
    # else, and streamed from by Conversations::LiveChannel alone: no page
    # carries this name, signed or not.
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

    def initialize(conversation_id:, position:, organisation:)
      @conversation_id = conversation_id
      @position = position
      @organisation = organisation
    end

    def call
      return unless Conversations.enabled_in?(@organisation)

      html = draw
      deliver(html) if html
    end

    private

    # A signal that cannot be drawn is a bug (a partial that no longer renders),
    # treated as an actor treats what it did not expect
    # (config.x.actors.reraise_unexpected): raised outside production, so a
    # spec shows it, and reported in production, where nothing is sent and the
    # written message still answers as written. Raised there, it reached the
    # actor after the commit like a failed transport (below).
    def draw
      ApplicationController.render(partial: 'organisations/conversations/live_signal', formats: [:html],
                                   locals: { stamp: self.class.stamp(conversation_id: @conversation_id,
                                                                     position: @position) })
    rescue StandardError => e
      raise if Rails.application.config.x.actors.reraise_unexpected

      report(e)
      nil
    end

    # A signal is a hint, and it is sent after the post committed: a transport
    # that fails (the cable adapter, Redis in production) is reported and never
    # raised. Raised, it reached the actor as an unexpected error after the
    # commit, the reply came back "not sent" although it was written, and the
    # author sent it again. The open pages still catch up: on a reconnect, when
    # the tab is looked at again (conversation_live_controller asks then,
    # whatever the stamps say), or with the next signal.
    def deliver(html)
      Turbo::StreamsChannel.broadcast_replace_to(self.class.stream(@conversation_id), target: SIGNAL_ID, html: html)
    rescue StandardError => e
      report(e)
    end

    def report(error)
      Rails.error.report(error, handled: true, severity: :warning, source: 'conversations.live_signal',
                                context: { conversation_id: @conversation_id })
    end
  end
end
