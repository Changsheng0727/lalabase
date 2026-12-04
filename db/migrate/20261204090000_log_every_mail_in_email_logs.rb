# frozen_string_literal: true

# The e-mail log listed notification mails only: a row needed a notification
# and an organisation. Invitations, the account mails of Devise (confirmation,
# password reset, unlock), the data export and the founder request were sent
# without a trace in /admin/email_logs.
#
# A row now either belongs to a notification (as before) or names the mailer
# that sent it (`source`, "InvitationMailer#invite_email"); the check states
# that one of the two is always there. The organisation is empty for a mail
# that belongs to no organisation (the account mails of Devise).
class LogEveryMailInEmailLogs < ActiveRecord::Migration[8.1]
  def change
    change_table :email_logs, bulk: true do |t|
      t.string :source
      t.change_null :notification_id, true
      t.change_null :organisation_id, true
      t.check_constraint 'notification_id IS NOT NULL OR source IS NOT NULL', name: 'email_logs_notification_or_source'
    end
  end
end
