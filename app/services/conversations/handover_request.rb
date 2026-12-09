# frozen_string_literal: true

# What a request to hand over one's conversations is ("Um Übergabe bitten" in the
# "···" of a member on the members page): one inbox row of the member, a system
# message whose subject is the organisation and whose payload names this action
# (written by Actors::RequestConversationHandover). The row names no conversation
# and holds no id of one: the admin who asks must not learn whether there is one.
#
# Three readers ask this module and nothing else: the two target helpers
# (NotificationsHelper and ApplicationHelper#notification_target_path: the row
# leads to the handover list of the organisation) and the words of the row
# (Inbox::ActivityLine#label, which the token inbox reads as well). Where
# conversations are off in the row's organisation, the row is a system message
# like any other: worded by its event, and led where each helper leads one
# (NotificationsHelper to the start of the organisation, the fallback of
# ApplicationHelper to the inbox), never into a 404.
#
# Entry point: row?
module Conversations
  module HandoverRequest
    ACTION = 'conversation_handover_requested'
    SUBJECT_TYPE = 'Organisation'

    module_function

    def row?(notification)
      notification.event_type.to_s == Notifications::Constants::EVENT_TYPE_SYSTEM_MESSAGE &&
        notification.notifiable_type == SUBJECT_TYPE &&
        notification.payload.is_a?(Hash) && notification.payload['action'] == ACTION
    end

    # A request in an organisation where conversations are on: worded as a request,
    # and it leads to the handover list. Asks the row first, so another row costs
    # nothing; the organisation is the row's own, read only while the switch of the
    # instance is off (a surface may not preload it).
    def on?(notification)
      row?(notification) && Conversations.enabled_in? { notification.organisation }
    end
  end
end
