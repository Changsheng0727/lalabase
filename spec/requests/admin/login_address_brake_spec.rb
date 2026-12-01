# frozen_string_literal: true

require 'rails_helper'

# The per-address brake of the admin login (Rack::Attack `admin_logins/email`)
# and the login itself read the same address, through Admin::LoginAttempt.
#
# The rule: an admin login names an account only through a form body sent as
# application/x-www-form-urlencoded, with `email` and `password` as text of
# valid encoding. Another content type answers 415, any other shape a plain
# refusal, and in neither case is a beuser looked up.
#
# Rack::Attack is switched on with a real store and a frozen clock (as in
# auth_throttle_spec.rb). Every attempt comes from its own client address, so
# the per-address bucket answers and not the one per client.
RSpec.describe 'Admin login: the brake and the door read one address', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:beuser) { create(:beuser, role: 'admin', active: true, email: 'root-admin@example.com') }
  let(:password) { attributes_for(:beuser)[:password] }
  let(:form_type) { 'application/x-www-form-urlencoded' }

  around do |example|
    enabled_was = Rack::Attack.enabled
    store_was = Rack::Attack.cache.store
    Rack::Attack.enabled = true
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    travel_to(Time.current) { example.run }
    Prosopite.resume
    Rack::Attack.cache.store = store_was
    Rack::Attack.enabled = enabled_was
  end

  def client(number)
    { 'REMOTE_ADDR' => "203.0.113.#{number}" }
  end

  def signed_in?
    session[:beuser_id].present?
  end

  def beuser_queries(&)
    capture_sql(&).grep(/\bbeusers\b/)
  end

  def query_with(email:, password:)
    "#{admin_log_in_path}?#{{ email: email, password: password }.to_query}"
  end

  it 'counts plain form guesses at one address from rotating clients and stops the sixth' do
    Prosopite.pause

    5.times do |i|
      post admin_log_in_path, params: { email: beuser.email, password: 'wrong-password' }, headers: client(i + 1)
      expect(response).to redirect_to(admin_log_in_path)
    end
    post admin_log_in_path, params: { email: beuser.email, password: 'wrong-password' }, headers: client(6)

    expect(response).to have_http_status(:too_many_requests)
  end

  it 'still signs in with the right form' do
    post admin_log_in_path, params: { email: beuser.email, password: password }, headers: client(1)

    expect(response).to redirect_to(admin_dashboard_path)
    expect(signed_in?).to be(true)
  end

  describe 'a body of another content type' do
    %w[application/json text/x-json application/jsonrequest application/problem+json].each do |type|
      it "does not sign in with the right password sent as #{type}" do
        body = { email: beuser.email, password: password }.to_json

        queries = beuser_queries do
          post admin_log_in_path, params: body, headers: client(1).merge('CONTENT_TYPE' => type)
        end

        expect(response).to have_http_status(:unsupported_media_type)
        expect(signed_in?).to be(false)
        expect(queries).to be_empty
      end
    end

    context 'with forgery protection on and a valid token' do
      around do |example|
        original = ActionController::Base.allow_forgery_protection
        ActionController::Base.allow_forgery_protection = true
        example.run
      ensure
        ActionController::Base.allow_forgery_protection = original
      end

      it 'refuses the JSON login for its content type, not for its token' do
        get admin_log_in_path, headers: client(1)
        token = Nokogiri::HTML(response.body).at('meta[name="csrf-token"]')&.[]('content') ||
                Nokogiri::HTML(response.body).at('input[name="authenticity_token"]')['value']
        body = { email: beuser.email, password: password }.to_json

        post admin_log_in_path, params: body,
                                headers: client(2).merge('CONTENT_TYPE' => 'application/json',
                                                         'X-CSRF-Token' => token)

        expect(response).to have_http_status(:unsupported_media_type)
        expect(signed_in?).to be(false)
      end
    end
  end

  it 'reads the form body, not an address and a password in the query' do
    queries = beuser_queries do
      post query_with(email: beuser.email, password: password),
           params: { email: 'someone-else@example.com' }, headers: client(1)
    end

    expect(signed_in?).to be(false)
    expect(queries).to be_empty
  end

  describe 'a list of addresses' do
    it 'does not sign in from a form list' do
      queries = beuser_queries do
        post admin_log_in_path, params: { email: [beuser.email, 'other@example.com'], password: password },
                                headers: client(1)
      end

      expect(response.status).to be < 500
      expect(signed_in?).to be(false)
      expect(queries).to be_empty
    end

    it 'does not sign in from a list in the query' do
      path = "#{admin_log_in_path}?#{{ email: [beuser.email], password: password }.to_query}"

      queries = beuser_queries { post path, params: { email: 'someone-else@example.com' }, headers: client(1) }

      expect(response.status).to be < 500
      expect(signed_in?).to be(false)
      expect(queries).to be_empty
    end
  end

  describe 'shapes that name no account' do
    {
      'an address as a hash' => 'email[x]=y&password=secret',
      'an address of bytes that are no UTF-8' => 'email=%FF&password=secret',
      'a password as a list' => 'email=root-admin%40example.com&password[]=secret',
      'a body Rack cannot parse' => 'email=a&email[]=b&password=secret'
    }.each do |label, raw|
      it "answers #{label} without an exception and without a lookup" do
        queries = beuser_queries do
          expect { post admin_log_in_path, params: raw, headers: client(1).merge('CONTENT_TYPE' => form_type) }
            .not_to raise_error
        end

        expect(response.status).to be < 500
        expect(signed_in?).to be(false)
        expect(queries).to be_empty
      end
    end
  end
end
