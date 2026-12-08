# frozen_string_literal: true

# Puts the invitation mails of a conversation write on the queue, once that write committed
# (Conversations::GuestInvitation#link!, Actors::ResendConversationInvitation): one per
# invitation, naming the person who invited this time, under the invitation's organisation
# whatever tenant the commit comes in.
#
# A mail that cannot be put on the queue because the database or the queue is away for a
# moment is reported and never raised, and it keeps neither the other mails nor what the
# write registered behind it (the inbox rows, the live signal) from going out: the
# conversation is written and is answered as written (root CLAUDE.md, "Nothing after the
# commit turns a written message into 'not sent'"). Anything else is a bug and is treated as
# Notifications::AnnounceRows treats one: raised outside production, reported in it.
#
# Entry point: call
module Conversations
  class InvitationMails
    UNREACHABLE = Notifications::AnnounceRows::UNREACHABLE

    def self.call(invitations:, inviter:, organisation:)
      new(invitations: invitations, inviter: inviter, organisation: organisation).call
    end

    def initialize(invitations:, inviter:, organisation:)
      @invitations = invitations
      @inviter = inviter
      @organisation = organisation
    end

    def call
      ActsAsTenant.with_tenant(@organisation) do
        @invitations.each { |invitation| send_mail(invitation) }
      end
      nil
    end

    private

    def send_mail(invitation)
      InvitationMailer.with(invitation: invitation, inviter: @inviter).invite_email.deliver_later
    rescue *UNREACHABLE => e
      report(e, invitation)
    rescue StandardError => e
      raise if Rails.application.config.x.actors.reraise_unexpected

      report(e, invitation)
    end

    def report(error, invitation)
      Rails.error.report(error, handled: true, severity: :warning, source: 'conversations.invitation_mails',
                                context: { invitation_id: invitation.id })
    end
  end
end
