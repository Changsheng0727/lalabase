# frozen_string_literal: true

# app/mailers/invitation_mailer.rb
#
# An invitation sent for a conversation (conversation_only, as a guest:
# Conversations::GuestInvitation, "Erneut einladen") names the person who
# invited this time (params[:inviter]; else the invitation's inviter) and the
# organisation, and nothing of the conversation: no title, no message, no
# other participant. Whoever holds the address learns who asked and where.
class InvitationMailer < ApplicationMailer
  def invite_email
    @invitation = params[:invitation]
    @organisation = @invitation.organisation
    @user = params[:inviter] || @invitation.inviter
    @guest = @invitation.conversation_only?
    @url = organisation_accept_invitation_url(organisation_id: @invitation.organisation_id, token: @invitation.token)
    # In the language of the invitation, subject and body. Without one (an
    # invitation sent before the column) the surrounding language, as before:
    # the job carries the language of the request that enqueued it.
    I18n.with_locale(@invitation.known_locale || I18n.locale) do
      mail(to: @invitation.email, subject: subject)
    end
  end

  private

  def subject
    return I18n.t('invitation_mailer.invite_email.subject') unless @guest

    I18n.t('invitation_mailer.invite_email.subject_guest', name: @user.display_name, organisation: @organisation.name)
  end

  # The organisation of the e-mail log row (EmailLogs::RecordDelivery). Private:
  # a public method of a mailer would be a mail action.
  def email_log_organisation
    @organisation
  end
end
