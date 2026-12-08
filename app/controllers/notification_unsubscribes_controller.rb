# frozen_string_literal: true

# Controller for notification unsubscribe links from emails
#
# PURPOSE:
# Allows users to unsubscribe from specific notification types directly
# from emails, without having to log in.
#
# WHY BUILT THIS WAY:
# - Token-based authentication for secure unsubscribe links
# - No login required for a better UX
# - Granular control per event type
# - Multi-tenancy support
#
# EXAMPLE:
# User clicks the "Unsubscribe" link in an email → lands here → can unsubscribe
#
# The link only shows a page; the button on it (PATCH) switches off. Mail
# scanners open the links of a mail before the person does, and a GET that
# switched something off would be done by them.
#
# The mail about new messages in a conversation (conversation_posted) has one
# setting of its own, for every organisation of the person, and no row of
# NotificationPreference: its link sets that setting to "never"
# (User::NotificationSettings#conversation_mail), and the page says so and
# leads on to the settings.
class NotificationUnsubscribesController < ApplicationController
  layout 'application_sessionless'

  skip_before_action :authenticate_user!
  before_action :verify_token
  before_action :load_subject

  def show
    @preference = find_or_build_preference unless conversation_mail?
  end

  def update
    if conversation_mail?
      result = Actors::SetConversationMail.call(current_user: @user,
                                                choice: User::NotificationSettings::CONVERSATION_MAIL_NEVER)
      return render_error(t('flash.notification_unsubscribes.processing_error')) unless result.success?

      return redirect_to unsubscribe_address, notice: t('flash.notification_unsubscribes.conversation_mail_off')
    end

    # Update preference to disable notifications
    preference = find_or_build_preference
    preference.enabled = false
    preference.save!

    redirect_to unsubscribe_address,
                notice: t('flash.notification_unsubscribes.unsubscribed', event_type: event_title)
  end

  private

  def load_subject
    @user = @unsubscribe_data[:user]
    @event_type = @unsubscribe_data[:event_type]
    @organisation = @unsubscribe_data[:organisation]
  end

  def conversation_mail?
    @event_type == Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED
  end
  helper_method :conversation_mail?

  # The event as the page and its notice name it: its title in the page's
  # language, never its key.
  def event_title
    t("notifications.titles.#{@event_type}", default: @event_type.to_s.humanize)
  end
  helper_method :event_title

  # The address of this page, in the language it is shown in: the mail's link
  # names its language, and the button and the page after it keep it without
  # a session.
  def unsubscribe_address
    unsubscribe_notifications_path(token: params[:token], locale: I18n.locale)
  end
  helper_method :unsubscribe_address

  def verify_token
    token = params[:token]

    begin
      payload = JWT.decode(token, Rails.application.secret_key_base, true, { algorithm: 'HS256' }).first

      # Check if token is expired
      if payload['exp'] && Time.at(payload['exp']) < Time.current
        render_error(t('flash.notification_unsubscribes.link_expired'))
        return
      end

      # Find user and organisation
      user = User.find_by(id: payload['user_id'])
      organisation = Organisation.find_by(id: payload['organisation_id'])

      unless user && organisation
        render_error(t('flash.notification_unsubscribes.link_invalid'))
        return
      end

      @unsubscribe_data = {
        user: user,
        event_type: payload['event_type'],
        organisation: organisation
      }
    rescue JWT::DecodeError, JWT::ExpiredSignature
      render_error(t('flash.notification_unsubscribes.link_error'))
    rescue StandardError => e
      Rails.logger.error "Unsubscribe error: #{e.message}"
      render_error(t('flash.notification_unsubscribes.processing_error'))
    end
  end

  def find_or_build_preference
    NotificationPreference.find_or_initialize_by(
      user: @user,
      organisation: @organisation,
      event_type: @event_type,
      channel: 'email',
      scope_type: nil,
      scope_id: nil
    )
  end

  def render_error(message)
    render plain: message, status: :bad_request
  end
end
