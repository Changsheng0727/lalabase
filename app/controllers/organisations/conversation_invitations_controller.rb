# frozen_string_literal: true

module Organisations
  # "Erneut einladen" at a conversation that waits for an invitation that
  # expired (the status line under the head of its lane,
  # organisations/conversations/_waiting). Behind the switch like the
  # conversations themselves (ConversationsSwitch).
  #
  # The conversation is found through the rule (policy_scope), so somebody who
  # does not read it gets the 404 of a conversation that does not exist. Whoever
  # reads it gets the line as it stands, whether or not anything was sent: a
  # participant who may not invite (a guest), an invitation accepted or
  # withdrawn meanwhile, one of another conversation. The line is what the
  # reader may see anyway, and an empty frame or an error page in its place
  # would leave a stale button standing or blank the line. The actor decides
  # whether anything is sent, and asks ConversationPolicy#invite_guest? again
  # with the invitation locked.
  #
  # The button stands in a frame of its own (the waiting line), so the answer is
  # that line drawn again: the reply field and its draft stay as they are. It
  # names the end of the period, so it runs in the zone the page of the
  # conversation runs in, the reader's own (ReaderTimeZone): the line must not
  # say another time after the click than before it.
  class ConversationInvitationsController < BaseController
    include ConversationsSwitch
    include ReaderTimeZone

    def resend
      conversation = policy_scope(Conversation).find(params[:conversation_id])
      authorize conversation, :show?
      Actors::ResendConversationInvitation.call(conversation: conversation, invitation_id: params[:id].to_s,
                                                current_user: current_user)
      render partial: 'organisations/conversations/waiting', locals: { conversation: conversation }, layout: false
    end
  end
end
