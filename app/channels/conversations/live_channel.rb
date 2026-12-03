# frozen_string_literal: true

# The one way a page listens to the live signal of a conversation
# (Conversations::LiveSignal): a subscription asks the read rule.
#
# A page names the conversation (the `conversation_id` of its stream source,
# ConversationsHelper#conversation_live_source) and nothing else. The channel
# streams only to a person Conversation.visible_to lets read it, in a session
# that was not signed out since the connection was made, while conversations
# are switched on in the conversation's organisation (the instance switch, else
# the organisation's own); everybody else is rejected, whatever they kept from a page
# they once had. There is no signed stream name to keep: a name signed by
# Turbo would open the stream through Turbo::StreamsChannel for good, without
# the rule, to whoever copied it (until 2026-11-30 the page carried one).
#
# The same question is asked again for every signal, before it is passed on.
# A subscription whose person no longer reads the conversation (the
# participation ended, the membership was deactivated, the account is gone)
# or whose session was signed out elsewhere hears nothing more: the stream
# stops. Until 2026-11-30 the rule was asked when a page subscribed only, and
# a tab left open in the background (it asks nothing while hidden, so it never
# got the 404 that makes a page leave) or a client that ignored that 404 kept
# learning when and how often the conversation was written in. A page whose
# stream stopped leaves at its next question (timeline?after=, 404).
#
# No tenant: a cable connection has none, and the rule is the whole question
# (participant row, active membership in the conversation's organisation).
module Conversations
  class LiveChannel < ApplicationCable::Channel
    def subscribed
      @conversation_id = listening_id(params[:conversation_id])
      return reject unless @conversation_id

      stream_from(Conversations::LiveSignal.stream(@conversation_id)) { |signal| pass_on(signal) }
    end

    private

    # A signal as the stream carries it (JSON, as Turbo broadcast it), passed
    # on as Action Cable's own handler would, while the question still holds.
    def pass_on(signal)
      return stop_all_streams unless listening_id(@conversation_id)

      transmit ActiveSupport::JSON.decode(signal)
    end

    # The id of the conversation as the database spells it, when this person
    # may listen to it now; nil for anything else (unknown, malformed, not
    # taking part, a session that was signed out, conversations switched off in
    # its organisation).
    def listening_id(value)
      return nil unless session_current?

      id = readable_id(value)
      id if id && Conversations.enabled_in? { organisation_of(id) }
    end

    # The organisation of a conversation this person reads, asked only while the
    # instance switch is off. Found once through the read rule
    # (Conversations::Locate, per organisation under its own tenant: a
    # conversation never moves to another organisation), then loaded again for
    # every signal, so a switch flipped since counts.
    def organisation_of(id)
      @organisation_id ||= Conversations::Locate.call(user: current_user, id: id)&.id
      Organisation.find_by(id: @organisation_id) if @organisation_id
    end

    # The session this connection was made with is still the person's: signing
    # out raises users.session_version (config/initializers/session_version.rb),
    # and the user of the connection was loaded with the number of its session.
    def session_current?
      User.where(id: current_user.id, session_version: current_user.session_version).exists?
    end

    def readable_id(value)
      return nil unless value.is_a?(String) && value.present?

      ActsAsTenant.without_tenant { Conversation.visible_to(current_user).where(id: value).pick(:id) }
    end
  end
end
