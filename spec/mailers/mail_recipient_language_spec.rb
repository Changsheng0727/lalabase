# frozen_string_literal: true

require 'rails_helper'

# A mail is written in the language its recipient chose (users.language_preference), not in
# the language of whatever request or job happened to send it. The notification mails are
# sent from a job that sets no language, so they came out in the default language for
# everybody; the Devise mails took the language of the request that enqueued them.
RSpec.describe 'The language of a mail', type: :mailer do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:ticket) { create(:ticket, project: project, organisation: organisation) }

  before do
    ActsAsTenant.current_tenant = organisation
    @queue_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
  end

  after do
    ActsAsTenant.current_tenant = nil
    ActiveJob::Base.queue_adapter = @queue_adapter
  end

  def words_of(mail)
    [mail.subject, Nokogiri::HTML(mail.html_part.body.to_s).text, mail.text_part.body.to_s].join("\n")
  end

  { 'en' => :de, 'de' => :en }.each do |language, around|
    it "writes a notification mail in #{language} while the sender runs in #{around}" do
      recipient = create(:user, language_preference: language)
      row = create(:notification, recipient: recipient, organisation: organisation, project: project,
                                  notifiable: ticket, event_type: 'system_message', channel: 'email',
                                  payload: { 'message' => 'Maintenance tonight.' })
      # The mail asks the row for a reader it lacks (see notification_mailer_wording_spec).
      row.define_singleton_method(:action_url) { nil } unless row.respond_to?(:action_url)

      words = I18n.with_locale(around) { words_of(NotificationMailer.system_message(row)) }

      expect(words).to include(I18n.t('notification_mailer.layout.footer_reason', locale: language))
      expect(words).not_to include(I18n.t('notification_mailer.layout.footer_reason', locale: around))
    end

    it "enqueues a Devise mail in #{language} while the request runs in #{around}" do
      user = create(:user, language_preference: language)

      ActionMailer::Base.deliveries.clear
      perform_enqueued_jobs do
        I18n.with_locale(around) { user.send(:send_devise_notification, :password_change) }
      end
      mail = ActionMailer::Base.deliveries.last

      expect(mail.subject).to eq(I18n.t('devise.mailer.password_change.subject', locale: language))
    end
  end
end
