# frozen_string_literal: true

module Actors
  # The person's answer to "Email about new messages" (never, when away,
  # always), for every organisation of the person
  # (User::NotificationSettings#conversation_mail). Called by the settings page
  # and by the unsubscribe link of the mail.
  #
  # Two writes, in one transaction: the answer in users.preferences, and the stop
  # the mail machinery wrote after a bounce, a complaint or an unsubscribe of the
  # provider (a row of notification_preferences) taken away. Apart, a failed
  # second write left the stop standing, and the answer read "never" although
  # the page said the new one was saved.
  #
  # The answer is written whatever was stored before: the settings page sends its
  # section with every save and asks only when it changed
  # (Organisations::NotificationsController#update_preferences).
  class SetConversationMail < BaseActor
    def initialize(current_user:, choice:)
      super()
      @current_user = current_user
      @choice = choice
    end

    def record
      current_user
    end

    def perform
      refuse_unknown_choice

      settings = current_user.notification_settings
      settings.store_conversation_mail!(@choice)
      settings.lift_conversation_mail_stop!
    end

    private

    def refuse_unknown_choice
      return if User::NotificationSettings::CONVERSATION_MAIL_CHOICES.include?(@choice)

      raise ActorError.new(I18n.t('services.actors.conversation_mail.invalid_choice'), code: :invalid_choice)
    end
  end
end
