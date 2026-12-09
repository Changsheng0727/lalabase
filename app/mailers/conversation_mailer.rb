# frozen_string_literal: true

# The mails to somebody who is left alone in conversations of one organisation:
# nobody else reads them, and no invitation into them waits for somebody else.
# #left_alone is written once per spell by Conversations::AloneSweepJob,
# #successor_proposed once per proposal of an admin by
# Conversations::SuccessorProposalJob. Each job hands it the conversations as
# values (ids, the title, the ids of the people, a count): the mailer reads no
# conversation.
#
# * The subject is fixed and neutral, a count and never a title: the e-mail log
#   keeps the subject (EmailLogs::RecordDelivery logs this mailer, with the
#   organisation of #email_log_organisation).
# * Per conversation: its name as the list names it to the person (the title,
#   else the others who take part), who left last where somebody did, how many
#   of the person's messages nobody else read (above zero only: a number and
#   never a name), a link to the conversation, and that a message reaches
#   somebody again once somebody is added.
# * In the recipient's language, from the sender of the mail about new messages
#   (NotificationMailer#conversation_posts) with its no-reply address, and with
#   its footer and unsubscribe link: the link sets the person's answer about the
#   mail of the conversations to "never" (NotificationUnsubscribesController),
#   which shuts this mail too (Conversations::MailGate).
class ConversationMailer < ApplicationMailer
  include Notifications::Constants

  layout 'notification_mailer'
  default from: -> { sender }

  # The language of the recipient, around the whole action (subject, body and
  # links); the job that sends it sets none.
  module InRecipientLanguage
    def process(action, *args)
      language = params[:user]&.language_preference
      I18n.with_locale(I18n.available_locales.map(&:to_s).include?(language) ? language : I18n.default_locale) { super }
    end
  end
  prepend InRecipientLanguage

  def left_alone
    @recipient = params[:user]
    @organisation = params[:organisation]
    @conversations = params[:conversations]
    @people = people_of(@conversations)
    @footer_scope = 'conversation_mailer.left_alone.footer'
    @unsubscribe_url = unsubscribe_url
    @preferences_url = preferences_url
    mail(to: @recipient.email, reply_to: noreply_address,
         subject: I18n.t('conversation_mailer.left_alone.subject', count: @conversations.size))
  end

  # The mail to somebody alone in conversations of one organisation for which an
  # admin proposed a successor (Conversations::SuccessorProposalJob), with the
  # same values per conversation as #left_alone minus who left: per
  # conversation its name, the sentence of the notice (who proposes whom, and
  # that the candidate then reads the whole history) and a link to it, where the
  # person accepts or declines. A fixed subject with a count, never a title.
  def successor_proposed
    @recipient = params[:user]
    @organisation = params[:organisation]
    @conversations = params[:conversations]
    @candidate = params[:candidate]
    @proposer = params[:proposer]
    @people = people_of(@conversations)
    @footer_scope = 'conversation_mailer.successor_proposed.footer'
    @unsubscribe_url = unsubscribe_url
    @preferences_url = preferences_url
    mail(to: @recipient.email, reply_to: noreply_address,
         subject: I18n.t('conversation_mailer.successor_proposed.subject', count: @conversations.size))
  end

  private

  # The sentence of the proposal, as the notice above the reply field words it
  # (ConversationsHelper#conversation_successor_sentence), in the recipient's
  # spelling of the names.
  def successor_sentence
    mode = @recipient.preference_store.name_display_mode
    proposer = @proposer.display_name(mode: mode)
    scope = 'views.organisations.conversations.alone.successor'
    return I18n.t("#{scope}.self_proposed", proposer: proposer) if @proposer.id == @candidate.id

    I18n.t("#{scope}.proposed", proposer: proposer, candidate: @candidate.display_name(mode: mode),
                                first_name: @candidate.first_name.presence || @candidate.display_name(mode: mode))
  end
  helper_method :successor_sentence

  # The name of a conversation as the list names it to the recipient: its
  # title, else the others who take part, in the recipient's spelling.
  def conversation_label(conversation)
    names = Array(conversation['people_ids']).filter_map { |id| @people[id] }
    conversation['title'].presence || names.to_sentence.presence ||
      I18n.t('views.organisations.conversations.shared.untitled')
  end
  helper_method :conversation_label

  # The line of the notice of the page: who left last, or nobody reads.
  def conversation_alone_line(conversation)
    departed = @people[conversation['departed_id']]
    return I18n.t('views.organisations.conversations.alone.nobody') unless departed

    I18n.t('views.organisations.conversations.show.system_entries.membership_ended', name: departed)
  end
  helper_method :conversation_alone_line

  # The list of the conversations with this one open (the lane on a desk, its
  # page on a phone), on the instance's main host, like the mail about new
  # messages.
  def conversation_url(conversation)
    Rails.application.routes.url_helpers.organisation_conversations_url(
      @organisation.id, ConversationsHelper::LIST_LANE_PARAM => conversation['id'],
                        host: default_url_options[:host], protocol: default_url_options[:protocol]
    )
  end
  helper_method :conversation_url

  # The names the mail shows, in the recipient's spelling, by account: the
  # others who take part and who left. An erased account is no user any more
  # and is left out.
  def people_of(conversations)
    ids = conversations.flat_map { |conversation| [*conversation['people_ids'], conversation['departed_id']] }.compact.uniq
    mode = @recipient.preference_store.name_display_mode
    User.where(id: ids).to_h { |user| [user.id, user.display_name(mode: mode)] }
  end

  # The token of the unsubscribe link of the mail about new messages.
  def unsubscribe_url
    payload = { user_id: @recipient.id, event_type: EVENT_TYPE_CONVERSATION_POSTED, organisation_id: @organisation.id,
                exp: 1.year.from_now.to_i }
    Rails.application.routes.url_helpers.unsubscribe_notifications_url(
      token: JWT.encode(payload, Rails.application.secret_key_base, 'HS256'), locale: I18n.locale.to_s,
      host: default_url_options[:host], protocol: default_url_options[:protocol]
    )
  end

  def preferences_url
    Rails.application.routes.url_helpers.preferences_organisation_notifications_url(
      @organisation.id, host: default_url_options[:host], protocol: default_url_options[:protocol]
    )
  end

  # The Reply-To and the sender of the mail about new messages
  # (NotificationMailer#noreply_address, #default_sender): an answer reaches no
  # person.
  def noreply_address
    ENV[NotificationMailer::NOREPLY_ADDRESS_VAR].to_s.strip.presence ||
      "noreply@#{default_url_options[:host].to_s.sub(/:\d+\z/, '').presence || 'localhost'}"
  end

  def sender
    return "#{@organisation.name} <#{@organisation.notification_sender_email}>" if @organisation&.notification_sender_email.present?

    ENV['SMTP_USERNAME'] || Rails.application.config.action_mailer.smtp_settings&.dig(:user_name) ||
      Rails.application.config.action_mailer.default_options&.dig(:from) ||
      "noreply@#{Rails.application.config.action_mailer.default_url_options&.dig(:host) || 'localhost'}"
  end

  # The organisation of the e-mail log row (EmailLogs::RecordDelivery). Private:
  # a public method of a mailer would be a mail action.
  def email_log_organisation
    @organisation
  end
end
