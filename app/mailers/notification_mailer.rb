# frozen_string_literal: true

# The NotificationMailer generates emails from notifications.
#
# PURPOSE:
# This mailer turns notification objects into appealing emails.
# It uses the notification data and creates contextually appropriate email templates.
#
# WHY BUILT THIS WAY:
# - Template-based emails for different event types
# - Reusable partials for common elements
# - Multi-tenancy support with organisation-specific customizations
# - Responsive email design for all devices
# - Unsubscribe links and preference management
#
# EXAMPLE:
# Notification "ticket_commented" → ticket_comment(notification, options)
# → Uses a template with ticket context and comment details

class NotificationMailer < ApplicationMailer
  # The Reply-To of a mail whose answer belongs in Lalabase (#noreply_address).
  NOREPLY_ADDRESS_VAR = 'MAILER_NOREPLY_ADDRESS'

  # Set default sender and layout
  default from: -> { default_sender }
  layout 'notification_mailer'

  # Every mail of this class takes its notification first and is written in the language its
  # recipient chose. The job that sends them sets no language, so without this the default
  # language wrote every mail, whoever read it. A module, because a public method defined in
  # the class itself would count as one more mail (ActionMailer's action_methods).
  module InRecipientLanguage
    def process(action, *args)
      I18n.with_locale(recipient_locale(args.first)) { super }
    end
  end
  prepend InRecipientLanguage

  def ticket_comment(notification, options = {})
    setup_notification_email(notification, options)

    @ticket = @notification.notifiable
    @comment = readable_by_recipient(find_related_comment)
    @previous_comment = find_previous_comment(@comment)
    @action_url = ticket_url(@ticket)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('ticket_comment')
    )
  end

  def ticket_assignment(notification, options = {})
    setup_notification_email(notification, options)

    @ticket = @notification.notifiable
    # GDPR: Resolve assignee from activity.secondary, not from payload PII
    activity = Activity.find_by(id: @notification.payload['activity_id'])
    @assignee = activity&.secondary&.full_name || I18n.t('notification_mailer.shared.unknown_person')
    @action_url = ticket_url(@ticket)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('ticket_assignment')
    )
  end

  def project_announcement(notification, options = {})
    setup_notification_email(notification, options)

    @project = @notification.notifiable
    @announcement = @notification.payload['announcement_content']
    @action_url = project_url(@project)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('project_announcement')
    )
  end

  def ticket_status_changed(notification, options = {})
    setup_notification_email(notification, options)

    @ticket = @notification.notifiable
    @old_status = @notification.payload['old_status']
    @new_status = @notification.payload['new_status']
    @action_url = @notification.action_url || ticket_url(@ticket)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('ticket_status_changed')
    )
  end

  def ticket_blocker(notification, options = {})
    setup_notification_email(notification, options)

    @ticket = @notification.notifiable
    @action_url = @notification.action_url || ticket_url(@ticket)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('ticket_blocker')
    )
  end

  def ticket_priority_changed(notification, options = {})
    setup_notification_email(notification, options)

    @ticket = @notification.notifiable
    @old_priority = @notification.payload['old_priority']
    @new_priority = @notification.payload['new_priority']
    @action_url = @notification.action_url || ticket_url(@ticket)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('ticket_priority_changed')
    )
  end

  def document_added(notification, options = {})
    setup_notification_email(notification, options)

    @document = @notification.notifiable
    @action_url = @notification.action_url || document_url(@document)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('document_added')
    )
  end

  def mention(notification, options = {})
    setup_notification_email(notification, options)

    @mentioned_in = @notification.notifiable
    @mention_context = @notification.payload['mention_context']
    @action_url = @notification.action_url || mention_url(@mentioned_in)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('mention')
    )
  end

  # One mail for a bulk change of several tickets (doc/ticket_bulk_edit_plan.md,
  # D4): the run's numbers come with the activity's parameters in the payload.
  # One mail for the three bulk runs (change, move, delete): the texts come
  # from the event type's own scope (slice 7).
  def tickets_bulk_changed(notification, options = {})
    setup_notification_email(notification, options)

    @action_url = notification_url(@notification)
    @run_parameters = @notification.payload['parameters'] || {}
    @bulk_scope = "notification_mailer.#{@notification.event_type}"

    mail(
      to: @recipient_email,
      subject: options[:subject] || default_subject(I18n.t("#{@bulk_scope}.subject", count: @run_parameters['count'].to_i))
    )
  end

  def system_message(notification, options = {})
    setup_notification_email(notification, options)

    @action_url = @notification.action_url

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('system_message')
    )
  end

  def index_completed(notification, options = {})
    setup_notification_email(notification, options)

    @repository = @notification.notifiable
    @action_url = repository_url(@repository)

    mail(
      to: @recipient_email,
      subject: options[:subject] ||
               default_subject(I18n.t('notification_mailer.index_completed.subject', repo: repository_full_name))
    )
  end

  def index_failed(notification, options = {})
    setup_notification_email(notification, options)

    @repository = @notification.notifiable
    # The error text lives on the index (already token-scrubbed by fail_index!),
    # NOT in the notification payload — the payload stays PII/secret-free.
    @error_message = @repository.try(:project_index)&.error_message
    @action_url = repository_url(@repository)

    mail(
      to: @recipient_email,
      subject: options[:subject] ||
               default_subject(I18n.t('notification_mailer.index_failed.subject', repo: repository_full_name))
    )
  end

  # The one mail about new messages in a conversation (Conversations::MailJob):
  # every post the row was written with, in full, with its author and time, read
  # through the rule as the recipient reads them now (ConversationPost.visible_to).
  # The row carries the newest Conversations::MailJob::MAX_POSTS of the posts it
  # is about (group_count): the mail counts the older ones, which stand only in
  # Lalabase.
  # The text is the message as written, never a translation kept at it. One
  # button into the conversation, the sentence that a reply by mail reaches
  # nobody, and a Reply-To that makes it true (#noreply_address): the sender is
  # a mailbox somebody may read (SMTP_USERNAME, or the organisation's own), and
  # a reply that landed there would be correspondence beside the conversation.
  # Never an author's login address. The subject is the conversation's title,
  # which is for the people in it: this mail goes to one of them only (the job
  # asks the read rule, and EmailDeliveryJob asks it again before the mail leaves).
  def conversation_posts(notification, options = {})
    setup_notification_email(notification, options)

    @conversation = @notification.notifiable
    @posts = ConversationPost.visible_to(@recipient)
                             .where(conversation_id: @conversation.id, id: Array(@notification.payload['post_ids']))
                             .with_rich_text_content.includes(:user).in_order.to_a
    @author_names = @posts.map { |post| conversation_post_author(post) }.uniq
    @earlier_count = [@notification.group_count.to_i - Array(@notification.payload['post_ids']).size, 0].max
    @total_count = @posts.size + @earlier_count
    @time_zone = @recipient.time_zone
    @action_url = conversation_mail_url(@conversation)
    @footer_scope = 'notification_mailer.conversation_posts.footer'

    mail(to: @recipient_email, reply_to: noreply_address, subject: options[:subject] || conversation_mail_subject)
  end

  def generic_notification(notification, options = {})
    setup_notification_email(notification, options)

    @action_url = notification_url(@notification)

    mail(
      to: @recipient_email,
      subject: options[:subject] || titled_subject('generic_notification')
    )
  end

  private

  # Where a reply goes that belongs in Lalabase and not in a mailbox: the
  # address in MAILER_NOREPLY_ADDRESS, else noreply@ the host the links of a
  # mail name (MAILER_DEFAULT_URL_HOST or the instance's host, without a port).
  # Read at every mail, like the sender. Whether a reply there bounces or is
  # dropped is the mail server's to say; it must reach no person.
  def noreply_address
    ENV[NOREPLY_ADDRESS_VAR].to_s.strip.presence ||
      "noreply@#{default_url_options[:host].to_s.sub(/:\d+\z/, '').presence || 'localhost'}"
  end

  # The title of the conversation, or who wrote when it has none.
  def conversation_mail_subject
    title = @conversation.title
    return default_subject(title) if title.present?

    default_subject(I18n.t('notification_mailer.conversation_posts.subject_untitled',
                           count: @total_count, names: @author_names.to_sentence))
  end

  # The author as the page names them to the recipient: User#display_name in the
  # recipient's spelling (User::PreferenceStore#name_display_mode), which falls
  # back to the address the author shows. An erased account is no user any more:
  # its posts read as written by somebody unknown.
  def conversation_post_author(post)
    return I18n.t('notification_mailer.shared.unknown_person') unless post.user

    post.user.display_name(mode: @recipient.preference_store.name_display_mode)
  end
  helper_method :conversation_post_author

  # The list of the conversations with this one open (the lane on a desk, its
  # page on a phone), on the instance's main host like every link of these mails:
  # that host leads a member on to the organisation's own one.
  def conversation_mail_url(conversation)
    Rails.application.routes.url_helpers.organisation_conversations_url(
      organisation_identifier,
      ConversationsHelper::LIST_LANE_PARAM => conversation.id,
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    )
  end

  def recipient_locale(notification)
    language = notification.try(:recipient)&.language_preference
    I18n.available_locales.map(&:to_s).include?(language) ? language : I18n.locale
  end

  def setup_notification_email(notification, options)
    @notification = notification
    @recipient = notification.recipient
    @recipient_email = options[:to] || @recipient.email
    @organisation = options[:organization] || notification.organisation
    @actor = notification.actor
    @unsubscribe_url = generate_unsubscribe_url(@recipient, notification.event_type)
    @preferences_url = generate_preferences_url(@recipient)

    # Set tenant context for URL generation
    ActsAsTenant.current_tenant = @organisation
  end

  def default_sender
    if @organisation&.notification_sender_email.present?
      "#{@organisation.name} <#{@organisation.notification_sender_email}>"
    else
      # Use SMTP username as sender to ensure authentication matches
      smtp_username = ENV['SMTP_USERNAME'] || Rails.application.config.action_mailer.smtp_settings&.dig(:user_name)
      smtp_username || Rails.application.config.action_mailer.default_options&.dig(:from) ||
        "noreply@#{Rails.application.config.action_mailer.default_url_options&.dig(:host) || 'localhost'}"
    end
  end

  # The subject of a mail about one record names it: "New comment on <ticket title>". This is
  # the one place a subject is written; until 2026-12-07 EmailDeliveryJob wrote English ones
  # over it. Without a title the plain subject stands alone.
  def titled_subject(action)
    title = subject_title(@notification.notifiable)
    default_subject(
      if title.present?
        I18n.t("notification_mailer.#{action}.subject_titled", title: title)
      else
        I18n.t("notification_mailer.#{action}.subject")
      end
    )
  end

  # Only records whose name every recipient of such a mail may read. A conversation is never
  # named here (its title is for the people in it), nor anything else the mail is not about.
  # The one mail that names a conversation is #conversation_posts, which goes to one of its
  # readers and carries the messages themselves.
  def subject_title(notifiable)
    case notifiable
    when Ticket, Note then notifiable.title
    when Project then notifiable.name
    when Document then notifiable.try(:name) || notifiable.try(:title)
    when ProjectRepository then notifiable.try(:full_name)
    when Notification then subject_title(notifiable.notifiable)
    end
  end

  def default_subject(base_subject)
    prefix = @organisation&.email_subject_prefix
    prefix.present? ? "[#{prefix}] #{base_subject}" : base_subject
  end

  def find_related_comment
    # Try to find the related comment/post from the activity
    activity_id = @notification.payload['activity_id']
    return nil unless activity_id

    activity = Activity.find_by(id: activity_id)
    return nil unless activity

    # If the activity has a secondary object (like a post), return that
    activity.secondary
  rescue StandardError
    nil
  end

  # The fanout picked readers of the comment, but this mail renders later, in a job:
  # a comment may have turned private in between (Post.readable_by)
  def readable_by_recipient(comment)
    comment if !comment.is_a?(Post) || comment.readable_by?(@recipient)
  end

  def find_previous_comment(current_comment)
    return nil unless current_comment.is_a?(Post)
    return nil unless current_comment.ticket

    # Find the previous post (comment) on the same ticket, chronologically before the
    # current one, among those the recipient may read
    current_comment.ticket.posts.readable_by(@recipient, current_comment.organisation)
                   .where('created_at < ?', current_comment.created_at)
                   .order(created_at: :desc)
                   .first
  rescue StandardError => e
    Rails.logger.warn "Failed to find previous comment: #{e.message}"
    nil
  end

  def ticket_url(ticket)
    return '#' unless ticket

    if defined?(@notification) && @notification.present?
      deeplink = notification_deeplink_url_for(@notification, source: 'email')
      return deeplink if deeplink.present?
    end

    Rails.application.routes.url_helpers.organisation_project_ticket_url(
      organisation_identifier,
      ticket.project,
      ticket,
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    )
  rescue StandardError => e
    Rails.logger.error "Failed to generate ticket URL: #{e.message}"
    fallback_url
  end

  def project_url(project)
    return '#' unless project

    if defined?(@notification) && @notification.present?
      deeplink = notification_deeplink_url_for(@notification, source: 'email')
      return deeplink if deeplink.present?
    end

    Rails.application.routes.url_helpers.organisation_project_url(
      organisation_identifier,
      project,
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    )
  rescue StandardError => e
    Rails.logger.error "Failed to generate project URL: #{e.message}"
    fallback_url
  end

  # Repo full_name comes from the notification payload (always present, PII-free);
  # fall back to the live record if the payload is ever missing it.
  def repository_full_name
    @notification.payload['full_name'].presence || @repository&.full_name || 'repository'
  end

  def repository_url(repository)
    return fallback_url unless repository

    Rails.application.routes.url_helpers.organisation_project_project_repositories_url(
      organisation_identifier,
      repository.project,
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    )
  rescue StandardError => e
    Rails.logger.error "Failed to generate repository URL: #{e.message}"
    fallback_url
  end

  def document_url(document)
    return '#' unless document

    # Handle different document types
    case document
    when Note
      if defined?(@notification) && @notification.present?
        deeplink = notification_deeplink_url_for(@notification, source: 'email')
        return deeplink if deeplink.present?
      end
      Rails.application.routes.url_helpers.organisation_project_note_url(
        organisation_identifier,
        document.project,
        document,
        host: default_url_options[:host],
        protocol: default_url_options[:protocol]
      )
    when Document
      if defined?(@notification) && @notification.present?
        deeplink = notification_deeplink_url_for(@notification, source: 'email')
        return deeplink if deeplink.present?
      end
      Rails.application.routes.url_helpers.organisation_project_document_url(
        organisation_identifier,
        document.project,
        document,
        host: default_url_options[:host],
        protocol: default_url_options[:protocol]
      )
    else
      fallback_url
    end
  rescue StandardError => e
    Rails.logger.error "Failed to generate document URL: #{e.message}"
    fallback_url
  end

  def mention_url(mentionable)
    # Generate URL based on what was mentioned in
    case mentionable
    when Ticket
      ticket_url(mentionable)
    when Project
      project_url(mentionable)
    else
      notification_url(@notification)
    end
  end

  def notification_url(notification)
    deeplink = notification_deeplink_url_for(notification, source: 'email')
    return deeplink if deeplink.present?

    Rails.application.routes.url_helpers.organisation_notification_url(
      organisation_identifier,
      notification,
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    )
  rescue StandardError => e
    Rails.logger.error "Failed to generate notification URL: #{e.message}"
    Rails.application.routes.url_helpers.organisation_dashboard_url(
      organisation_identifier,
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    )
  end

  def notification_deeplink_url_for(notification, source: nil)
    return nil unless notification

    options = {
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    }
    options[:source] = source if source.present?

    Rails.application.routes.url_helpers.open_organisation_notification_url(
      organisation_identifier,
      notification,
      options
    )
  rescue StandardError => e
    Rails.logger.warn "Failed to generate notification deeplink url for #{notification.id}: #{e.message}"
    nil
  end

  # The page behind the link has no session, so it would take its language from
  # the browser: the link names the language this mail is written in
  # (InRecipientLanguage), and the page remembers it for its button.
  def generate_unsubscribe_url(recipient, event_type)
    Rails.application.routes.url_helpers.unsubscribe_notifications_url(
      token: generate_unsubscribe_token(recipient, event_type),
      locale: I18n.locale.to_s
    )
  rescue StandardError
    '#'
  end

  def generate_preferences_url(_recipient)
    Rails.application.routes.url_helpers.preferences_organisation_notifications_url(
      organisation_identifier,
      host: default_url_options[:host],
      protocol: default_url_options[:protocol]
    )
  rescue StandardError => e
    Rails.logger.error "Failed to generate notification preferences URL: #{e.message}"
    '#'
  end

  def generate_unsubscribe_token(recipient, event_type)
    # Generate a secure token for unsubscribe links
    payload = {
      user_id: recipient.id,
      event_type: event_type,
      organisation_id: @organisation.id,
      exp: 1.year.from_now.to_i
    }

    JWT.encode(payload, Rails.application.secret_key_base, 'HS256')
  rescue StandardError
    'invalid'
  end

  def organisation_identifier
    @organisation&.id
  end

  def fallback_url
    @notification ? notification_url(@notification) : '#'
  rescue StandardError => e
    Rails.logger.error "Failed to generate fallback notification URL: #{e.message}"
    '#'
  end
end
