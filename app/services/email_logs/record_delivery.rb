# frozen_string_literal: true

# Writes one row of the e-mail log for a mail a mailer delivered (or failed to
# deliver), so /admin/email_logs shows every mail the instance sends and not
# only the notification mails. Called for every mailer by the delivery callback
# in config/initializers/email_log.rb.
#
# Until 2026-12-04 only EmailDeliveryJob wrote rows, and a row needed a
# notification: invitations, Devise's account mails, the data export and the
# founder request left no trace.
#
# What it stores: the mailer and its action (`source`), the recipients, the
# subject, the sender, sent or failed with the error, the organisation when the
# mailer names one (#email_log_organisation, a private method of the mailer).
#
# ⚠️ What it never stores: the body. These mails carry links that act as keys
# (the invitation token, the password reset, the confirmation, the unlock), and
# the log is read in the admin area and kept for a year. The notification mails
# keep their body as before: EmailDeliveryJob writes their rows itself, which is
# why NotificationMailer is skipped here.
#
# A failure to log never fails a delivery: the mail is out, and a raise here
# would let the job run again and send it twice. Outside production it raises
# (config.x.actors.reraise_unexpected), so a spec sees a broken log.
module EmailLogs
  class RecordDelivery
    ERROR_LENGTH = 500

    def self.call(**)
      new(**).call
    end

    def initialize(mailer:, error: nil)
      @mailer = mailer
      @error = error
    end

    def call
      return unless loggable?

      ActsAsTenant.without_tenant { EmailLog.create!(attributes) }
    rescue StandardError => e
      raise if Rails.application.config.x.actors.reraise_unexpected

      Rails.error.report(e, handled: true, context: { email_log_source: source })
      nil
    end

    private

    attr_reader :mailer, :error

    def loggable?
      return false if mailer.is_a?(NotificationMailer)
      # A mailer action that returned without calling `mail` sends nothing
      # (FounderSignupMailer without an operator address): ActionMailer hands
      # out a NullMail then.
      return false unless message.is_a?(Mail::Message)

      message.perform_deliveries != false
    end

    def message
      mailer.message
    end

    def attributes
      {
        source: source,
        organisation_id: organisation&.id,
        recipient_email: Array(message.to).join(', ').presence,
        subject: message.subject,
        status: error ? :failed : :sent,
        sent_at: error ? nil : Time.current,
        failed_at: error ? Time.current : nil,
        failure_reason: error && "#{error.class}: #{error.message}".truncate(ERROR_LENGTH),
        provider_message_id: error ? nil : message.message_id,
        # A resend runs EmailDeliveryJob, which only knows notifications.
        can_retry: false,
        metadata: { 'from' => Array(message.from).first }
      }
    end

    def source
      "#{mailer.class.name}##{mailer.action_name}"
    end

    def organisation
      return unless mailer.respond_to?(:email_log_organisation, true)

      mailer.send(:email_log_organisation)
    end
  end
end
