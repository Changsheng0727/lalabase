# frozen_string_literal: true

# Closes a controller of the conversations while they are switched off
# (Conversations.enabled?, LALABASE_CONVERSATIONS): every action answers as if
# the address did not exist. The routes ask the same question, so a request
# normally ends there; this is the second door, for a route that is added
# without the constraint. Asked first, before the organisation is looked up.
#
# Only the doors hang on the switch. Who reads a conversation is a rule of the
# data and is asked the same way with the switch on or off.
module ConversationsSwitch
  extend ActiveSupport::Concern

  included do
    prepend_before_action :require_conversations
  end

  private

  def require_conversations
    raise ActionController::RoutingError, 'Not Found' unless Conversations.enabled?
  end
end
