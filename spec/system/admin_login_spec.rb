# frozen_string_literal: true

require 'rails_helper'

# The real admin login form in a real browser. The door reads only a form body
# sent as application/x-www-form-urlencoded (Admin::LoginAttempt), and a
# request spec cannot prove the browser sends that: rack-test sets the content
# type itself. Here Turbo submits the form (the layout loads it), with the
# brake switched on, as in production.
RSpec.describe 'Admin login (System)', type: :system do
  let!(:beuser) { create(:beuser, role: 'admin', active: true, email: 'root-admin@example.com') }
  let(:password) { attributes_for(:beuser)[:password] }

  around do |example|
    enabled_was = Rack::Attack.enabled
    store_was = Rack::Attack.cache.store
    Rack::Attack.enabled = true
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rack::Attack.cache.store = store_was
    Rack::Attack.enabled = enabled_was
  end

  def submit_login(email:, password:)
    visit admin_log_in_path
    fill_in 'email', with: email
    fill_in 'password', with: password
    click_on I18n.t('views.admin.sessions.new.submit')
  end

  it 'signs in through the form Turbo submits' do
    submit_login(email: beuser.email, password: password)

    expect(page).to have_current_path(admin_dashboard_path)
    expect(page.evaluate_script('typeof window.Turbo')).to eq('object')
  end

  it 'sends a wrong password back to the login page' do
    submit_login(email: beuser.email, password: 'wrong-password')

    expect(page).to have_current_path(admin_log_in_path)
    expect(page).to have_text(I18n.t('flash.admin.sessions.invalid_credentials'))
  end
end
