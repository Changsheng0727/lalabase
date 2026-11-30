# frozen_string_literal: true

# The one way a page listens to the live signal of a conversation
# (Conversations::LiveSignal): a subscription asks the read rule.
#
# A page names the conversation (the `conversation_id` of its stream source,
# ConversationsHelper#conversation_live_source) and nothing else. The channel
# streams only to a person Conversation.visible_to lets read it, while
# conversations are switched on; everybody else is rejected, whatever they
# kept from a page they once had. There is no signed stream name to keep: a
# name signed by Turbo would open the stream through Turbo::StreamsChannel for
# good, without the rule, to whoever copied it (until 2026-11-30 the page
# carried one).
#
# The rule is asked when a page subscribes, not for every signal. A page that
# was open when its reader's participation ended still hears the next signal;
# its question for the post (timeline?after=) then answers 404 and the page
# leaves. A new subscription after that is rejected.
#
# No tenant: a cable connection has none, and the rule is the whole question
# (participant row, active membership in the conversation's organisation).
module Conversations
  class LiveChannel < ApplicationCable::Channel
    def subscribed
      id = Conversations.enabled? ? readable_id(params[:conversation_id]) : nil
      return reject unless id

      stream_from Conversations::LiveSignal.stream(id)
    end

    private

    # The id of the conversation as the database spells it, when this person
    # reads it; nil for anything else (unknown, malformed, not taking part).
    def readable_id(value)
      return nil unless value.is_a?(String) && value.present?

      ActsAsTenant.without_tenant { Conversation.visible_to(current_user).where(id: value).pick(:id) }
    end
  end
end
