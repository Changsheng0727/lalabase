# frozen_string_literal: true

require 'rails_helper'

# /admin/email_logs listed notification mails only: invitations and the
# account mails of Devise left no row (2026-12-04). Every mailer now logs what
# it delivers through the callback in config/initializers/email_log.rb.
# These examples deliver for real (deliver_now, test delivery method) and read
# the log afterwards.
RSpec.describe EmailLogs::RecordDelivery do
  let(:organisation) { create(:organisation, name: 'Acme') }
  let(:invitation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:invitation, organisation: organisation, email: 'new.user@example.com', token: 'tok3n4acme')
    end
  end

  def logs
    EmailLog.unscoped.where.not(source: nil)
  end

  def deliver_invitation
    InvitationMailer.with(invitation: invitation).invite_email.deliver_now
  end

  describe 'an invitation' do
    it 'writes one row with the mailer, the organisation, the recipient and the subject' do
      expect { deliver_invitation }.to change { logs.count }.by(1)

      log = logs.sole
      expect(log).to have_attributes(
        source: 'InvitationMailer#invite_email',
        organisation_id: organisation.id,
        notification_id: nil,
        recipient_email: 'new.user@example.com',
        subject: I18n.t('invitation_mailer.invite_email.subject'),
        status: 'sent',
        can_retry: false
      )
      expect(log.sent_at).to be_present
      expect(log.provider_message_id).to be_present
    end

    it 'stores no body: the accept link is a key' do
      deliver_invitation
      log = logs.sole

      expect(log.body_html_compressed).to be_nil
      expect(log.body_text).to be_nil
      expect(log.body_preview).to be_nil
      expect(log.attributes.values.compact.map(&:to_s).join).not_to include('tok3n4acme')
    end

    it "keeps the invitation's organisation when another tenant is set" do
      other = create(:organisation)
      ActsAsTenant.with_tenant(other) { deliver_invitation }

      expect(logs.sole.organisation_id).to eq(organisation.id)
    end

    it 'is logged when sent the way the invitations page sends it (deliver_later)' do
      with_delivered_mails do
        ActsAsTenant.with_tenant(organisation) do
          InvitationMailer.with(invitation: invitation).invite_email.deliver_later
        end
      end

      expect(logs.sole).to have_attributes(source: 'InvitationMailer#invite_email', organisation_id: organisation.id)
    end

    it 'is never offered for a resend (the resend only knows notifications)' do
      deliver_invitation

      expect(logs.sole.can_resend?).to be(false)
    end
  end

  describe 'an account mail of Devise' do
    let(:user) { create(:user, email: 'reset.me@example.com') }

    it 'writes a row without an organisation and without the reset token' do
      # Devise sends through deliver_later (User#send_devise_notification).
      with_delivered_mails do
        ActsAsTenant.without_tenant { user.send_reset_password_instructions }
      end

      log = logs.sole
      expect(log).to have_attributes(
        source: 'Devise::Mailer#reset_password_instructions',
        organisation_id: nil,
        recipient_email: 'reset.me@example.com',
        status: 'sent'
      )
      expect(log.body_html_compressed).to be_nil
      expect(log.body_text).to be_nil
      expect(log.body_preview).to be_nil
    end
  end

  # EmailDeliveryJob writes the row of a notification mail itself (it knows the
  # notification and keeps the body); a second row from the callback would
  # count every notification twice.
  it 'leaves a notification mail to EmailDeliveryJob (no second row)' do
    mailer = NotificationMailer.new
    allow(mailer).to receive(:message).and_return(Mail.new(to: 'someone@example.com', subject: 'Hello'))

    expect { described_class.call(mailer: mailer) }.not_to(change { EmailLog.unscoped.count })
  end

  it 'writes nothing for a mailer action that sent nothing' do
    allow(SystemSetting).to receive(:founder_signup_notification_email).and_return(nil)
    signup = instance_double(FounderSignup, account: nil, company_name: 'Acme')
    allow(SystemSetting).to receive(:founder_signup_console_url).and_return(nil)

    expect { FounderSignupMailer.new_request(signup).deliver_now }.not_to(change { EmailLog.unscoped.count })
  end

  it 'writes a failed row and raises again when the delivery fails' do
    allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::SMTPFatalError.new('550 no such user'))

    expect { deliver_invitation }.to raise_error(Net::SMTPFatalError)

    log = logs.sole
    expect(log).to have_attributes(status: 'failed', sent_at: nil, provider_message_id: nil)
    expect(log.failure_reason).to include('Net::SMTPFatalError').and include('550 no such user')
    expect(log.failed_at).to be_present
  end

  context 'when the row cannot be written' do
    before do
      allow(EmailLog).to receive(:create!).and_raise(ActiveRecord::ConnectionNotEstablished)
    end

    it 'raises outside production, so a spec sees a broken log' do
      expect { deliver_invitation }.to raise_error(ActiveRecord::ConnectionNotEstablished)
    end

    it 'reports in production and never fails the delivery (a retry would send it twice)' do
      allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)
      allow(Rails.error).to receive(:report)

      expect { deliver_invitation }.to change { ActionMailer::Base.deliveries.size }.by(1)
      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(ActiveRecord::ConnectionNotEstablished),
              hash_including(handled: true, context: { email_log_source: 'InvitationMailer#invite_email' }))
    end
  end
end
