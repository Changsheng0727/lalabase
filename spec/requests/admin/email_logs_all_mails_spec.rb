# frozen_string_literal: true

require 'rails_helper'

# The mail log listed notification mails only, and invitations sent from the
# members page never showed up in /admin/email_logs (2026-12-04). Every mailer
# now writes a row (EmailLogs::RecordDelivery); the admin pages show such a
# row with its kind and say that its text is not kept.
RSpec.describe 'Admin::EmailLogs for mails other than notifications', type: :request do
  let(:admin_beuser) { create(:beuser) }
  let(:organisation) { create(:organisation, name: 'Acme') }
  let(:invitation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:invitation, organisation: organisation, email: 'invited.person@example.com')
    end
  end

  before do
    InvitationMailer.with(invitation: invitation).invite_email.deliver_now
    post admin_log_in_path, params: { email: admin_beuser.email, password: admin_beuser.password }
  end

  let(:log) { EmailLog.unscoped.find_by!(source: 'InvitationMailer#invite_email') }

  it 'lists the invitation with its kind and organisation' do
    get admin_email_logs_path

    expect(response).to have_http_status(:ok)
    row = Nokogiri::HTML(response.body).css('tbody tr').find { |tr| tr.text.include?('invited.person@example.com') }
    expect(row).to be_present
    expect(row.text).to include('Einladung').and include('Acme')
  end

  it 'says on the preview that the text of such a mail is not kept' do
    get admin_email_log_path(log)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Einladung')
      .and include(I18n.t('views.admin.email_logs.show.body_not_stored', locale: :de))
  end

  it 'offers no resend for it' do
    get admin_email_logs_path

    expect(response.body).not_to include(resend_admin_email_log_path(log))
  end

  it 'names the kind in the CSV export' do
    get export_admin_email_logs_path

    row = CSV.parse(response.body, headers: true).find { |r| r['Recipient'] == 'invited.person@example.com' }
    expect(row['Kind']).to eq('invitation_mailer_invite_email')
  end
end
