# frozen_string_literal: true

module Actors
  # "Erneut einladen" at a conversation: an invitation into it that expired is
  # sent again, as the members page sends one again (sent_at now, the mail),
  # on a route of the conversation, because the members page's own is for
  # admins. Whoever may invite into the conversation may
  # (ConversationPolicy#invite_guest?: a participant whose role takes a seat).
  #
  # The invitation is found among the pending ones sent for THIS conversation
  # and locked, and no conversation row is locked at all: every write of an
  # invitation locks the invitation before any conversation, and an acceptance
  # that commits while this waits leaves nothing to send. An invitation that is
  # still redeemable is not sent again (`resent` false): the line showed it as
  # expired to two people at once, or a page was old. So an address gets at most
  # one mail per period of validity from this door.
  #
  # The mail goes after the commit and names the person who sent it again
  # (Conversations::InvitationMails: a mail that cannot be queued is reported,
  # and the invitation stands sent). Nothing is sent in the demo.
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
        refuse!(:invitations_unavailable) if Lalabase::Demo.enabled?
        @invitation = @conversation.pending_invitations.lock.find_by(id: @invitation_id.to_s) || refuse!(:not_found)
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).invite_guest?
        next unless @invitation.out_of_date?

        @invitation.update!(sent_at: Time.current)
        @resent = true
      end
    end

    private

    def enqueue_jobs
      return unless @resent

      invitation = @invitation
      inviter = current_user
      organisation = @conversation.organisation
      enqueue_after_commit do
        Conversations::InvitationMails.call(invitations: [invitation], inviter: inviter, organisation: organisation)
      end
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code == :not_found ? :forbidden : code}"), code: code)
    end
  end
end
