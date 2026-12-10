# frozen_string_literal: true

require 'rails_helper'

# What:  the Rack::Attack bucket of the AI connection test (ai_connection_checks/user):
#        "Verbindung testen" and a save with "Speichern und prüfen" count per signed-in
#        person, and every other request stays out of it.
# Why:   each test asks the configured model for one short answer, booked nowhere and
#        past the opt-in and the quota (Lalabase::Llm::ConnectionCheck). On a package or
#        a system credential those tokens are the operator's, and any account admin of
#        any organisation may press the button.
# How:   the discriminator on requests built like the browser's, and the real
#        middleware with Rack::Attack switched on for the limit itself.
RSpec.describe 'The throttle bucket of the AI connection test', :ci_guard, type: :request do
  let(:person) { instance_double(User, id: 'user-1') }
  let(:test_path) { '/org/nord/ai_settings/test_connection' }
  let(:configuration_path) { '/org/nord/ai_configuration' }

  def request_to(path, method: 'POST', params: {}, signed_in: true)
    env = Rack::MockRequest.env_for(path, method: method, params: params, 'REMOTE_ADDR' => '192.168.0.1')
    env['warden'] = instance_double(Warden::Proxy, user: signed_in ? person : nil)
    Rack::Attack::Request.new(env)
  end

  def bucket(request) = Rack::Attack.throttles.fetch('ai_connection_checks/user').block.call(request)

  it 'counts both buttons in the bucket of the person, or of the address without a session' do
    aggregate_failures do
      expect(bucket(request_to(test_path))).to eq('user-1')
      expect(bucket(request_to("#{test_path}.html"))).to eq('user-1')
      expect(bucket(request_to(configuration_path, method: 'PATCH', params: { check: '1' }))).to eq('user-1')
      expect(bucket(request_to(configuration_path, params: { _method: 'patch', check: '1' }))).to eq('user-1')
      expect(bucket(request_to(test_path, signed_in: false))).to eq('192.168.0.1')
    end
  end

  it 'leaves out a save without the check and every other request' do
    aggregate_failures do
      { 'a save without the check' => request_to(configuration_path, method: 'PATCH', params: { ai_provider: 'openai' }),
        'the removal of the access' => request_to(configuration_path, method: 'DELETE', params: { check: '1' }),
        'the page of the access' => request_to(configuration_path, method: 'GET', params: { check: '1' }),
        'the AI settings page' => request_to('/org/nord/ai_settings', method: 'GET'),
        'the opt-in' => request_to('/org/nord/ai_settings/activate') }.each do |what, request|
        expect(bucket(request)).to be_nil, what
      end
    end
  end

  describe 'through the middleware' do
    let(:organisation) { create(:organisation) }
    let(:admin) do
      create(:user).tap do |each|
        ActsAsTenant.with_tenant(organisation) do
          create(:membership, user: each, organisation: organisation, role: create(:admin_role, organisation: organisation))
        end
      end
    end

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

    it 'passes up to the limit across both buttons and answers 429 past it' do
      probe = instance_double(Lalabase::Llm::OpenAiProvider, connectivity_check: true, answer_check: true,
                                                             customer_endpoint?: false)
      allow(Lalabase::Llm::Factory).to receive_messages(chat_probe: probe, own_chat_access?: true)
      sign_in admin

      Prosopite.pause do
        (Rack::Attack::AI_CONNECTION_CHECKS_LIMIT - 1).times do
          post test_connection_organisation_ai_settings_path(organisation)
          expect(response).to have_http_status(:redirect)
        end
        patch organisation_ai_configuration_path(organisation),
              params: { ai_provider: 'openai', ai_access_token: "sk-#{'x' * 30}", check: '1' }
        expect(response).to have_http_status(:redirect)

        post test_connection_organisation_ai_settings_path(organisation)
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(probe).to have_received(:answer_check).exactly(Rack::Attack::AI_CONNECTION_CHECKS_LIMIT).times
    end
  end
end
