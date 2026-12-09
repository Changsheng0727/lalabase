# frozen_string_literal: true

require 'rails_helper'

# What: the push switch in the admin system settings (SystemSetting
#   push_delivery_enabled, Admin::SystemSettingsController#update_push_delivery).
# Why: an operator turns push to clients off for the whole instance. Only a
#   backend account may do that: a visitor without a backend session and a
#   signed-in user of the application are turned away and the setting stays.
RSpec.describe 'Admin::SystemSettings push delivery', :ci_guard, type: :request do
  let(:admin_beuser) { create(:beuser) }

  before { allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['push.example.com']) }

  def log_in_admin
    post admin_log_in_path, params: { email: admin_beuser.email, password: admin_beuser.password }
    expect(response).to redirect_to(admin_dashboard_path)
  end

  it 'is on while nobody has set it' do
    expect(SystemSetting.find_by(key: 'push_delivery_enabled')).to be_nil
    expect(SystemSetting.push_delivery_enabled?).to be(true)
  end

  it 'shows the switch with the allowed hosts and the state' do
    log_in_admin

    get admin_system_settings_path

    expect(response).to have_http_status(:ok)
    body = response.body
    expect(body).to include('id="push-delivery-settings"')
    expect(body).to include(CGI.escapeHTML(I18n.t('views.admin.system_settings.push_delivery.title')))
    expect(body).to include('push.example.com')
    expect(body).to include(CGI.escapeHTML(I18n.t('views.admin.system_settings.push_delivery.status_enabled')))
  end

  it 'has every text of the section in German and in English' do
    keys = %w[title intro hosts_hint label status_enabled status_disabled btn_save]
    %i[de en].each do |locale|
      keys.each do |key|
        expect(I18n.exists?("views.admin.system_settings.push_delivery.#{key}", locale)).to be(true), "#{locale} #{key}"
      end
      expect(I18n.exists?('flash.admin.system_settings.push_delivery_updated', locale)).to be(true)
    end
  end

  it 'lets a backend account switch push off and on again' do
    log_in_admin

    patch admin_update_push_delivery_path, params: { push_delivery_enabled: 'false' }

    expect(response).to redirect_to(admin_system_settings_path)
    expect(SystemSetting.push_delivery_enabled?).to be(false)

    get admin_system_settings_path
    expect(response.body).to include(CGI.escapeHTML(I18n.t('views.admin.system_settings.push_delivery.status_disabled')))

    patch admin_update_push_delivery_path, params: { push_delivery_enabled: 'true' }, as: :turbo_stream

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('push-delivery-settings')
    expect(SystemSetting.push_delivery_enabled?).to be(true)
  end

  it 'reads an unchecked box (no parameter) as off' do
    log_in_admin

    patch admin_update_push_delivery_path

    expect(SystemSetting.push_delivery_enabled?).to be(false)
  end

  describe 'who may switch' do
    it 'turns away a visitor without a backend session, and lets a backend account through' do
      patch admin_update_push_delivery_path, params: { push_delivery_enabled: 'false' }

      expect(response).to redirect_to(admin_log_in_path)
      expect(SystemSetting.push_delivery_enabled?).to be(true)

      log_in_admin
      patch admin_update_push_delivery_path, params: { push_delivery_enabled: 'false' }
      expect(SystemSetting.push_delivery_enabled?).to be(false)
    end

    it 'turns away a signed-in user of the application, and lets a backend account through' do
      sign_in create(:user, email: 'person@example.com')

      patch admin_update_push_delivery_path, params: { push_delivery_enabled: 'false' }

      expect(response).to redirect_to(admin_log_in_path)
      expect(SystemSetting.push_delivery_enabled?).to be(true)

      log_in_admin
      patch admin_update_push_delivery_path, params: { push_delivery_enabled: 'false' }
      expect(SystemSetting.push_delivery_enabled?).to be(false)
    end
  end
end
