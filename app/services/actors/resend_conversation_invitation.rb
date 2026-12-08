# frozen_string_literal: true

module Actors
  # "Erneut einladen" at a conversation: an invitation into it whose period here
  # ended is sent again (Conversations::GuestInvitation with `renewing:`), on a
  # route of the conversation, because the members page sends no invitation into
  # a conversation again. Whoever may invite into the conversation may
  # (ConversationPolicy#invite_guest?: a participant whose role takes a seat);
  # the service asks.
  #
  # The row is found among those the conversation waits for
  # (Conversation#waiting_invitations): an invitation of another conversation, or
  # one accepted into this one, names nothing here. The period starts again in
  # this conversation alone, and the address gets one invitation it can accept in
  # the organisation: the one another conversation sent it since, or this one.
  # No conversation row is locked: every write of an invitation locks the
  # address and the invitation before any conversation. A row whose period still
  # runs is sent nothing again (`resent` false): the line showed it as expired to
  # two people at once, or a page was old.
  #
  # The mail goes after the commit and names the person who sent it again
  # (Conversations::InvitationMails: a mail that cannot be queued is reported, and
  # the invitation stands sent). Nothing is sent in the demo.
  class ResendConversationInvitation < BaseActor
    def initialize(conversation:, invitation_id:, current_user:)
      super()
      @conversation = conversation
      @invitation_id = invitation_id
      @current_user = current_user
      @resent = false
    end

    attr_reader :resent

    def record
      @invitation
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        row = @conversation.waiting_invitations.find_by(invitation_id: @invitation_id.to_s) || refuse!(:not_found)
        sent = Conversations::GuestInvitation.call(conversation: @conversation, current_user: current_user, renewing: row)
        @invitation = sent.invitations.first || row.invitation
        @resent = sent.mailed.any?
      end
    end

    private

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code == :not_found ? :forbidden : code}"), code: code)
    end
  end
end
