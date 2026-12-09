# frozen_string_literal: true

require 'rails_helper'

# What:  the Rack::Attack bucket of "Nachfolge vorschlagen …"
#        (conversation_successions/user): the POST that proposes a successor
#        counts per signed-in person, and every other request stays out of it.
# Why:   each proposal enqueues a job that mails everybody who is alone in a
#        conversation of the organisation. The bucket of the address alone
#        would let one admin mail the same people again and again.
# How:   the discriminator on requests built like the browser's, and the real
#        middleware with Rack::Attack switched on for the limit itself.
RSpec.describe 'The throttle bucket of successor proposals', :ci_guard, :conversations_on, type: :request do
  let(:person) { instance_double(User, id: 'user-1') }
  let(:path) { '/org/nord/conversation_succession' }

  def request_to(path, method: 'POST', signed_in: true)
    env = Rack::MockRequest.env_for(path, method: method, params: { conversation_succession: { candidate_id: 'x' } },
                                          'REMOTE_ADDR' => '192.168.0.1')
    env['warden'] = instance_double(Warden::Proxy, user: signed_in ? person : nil)
    Rack::Attack::Request.new(env)
  end

  def bucket(request) = Rack::Attack.throttles.fetch('conversation_successions/user').block.call(request)

  it 'counts the proposal in the bucket of the person, or of the address without a session' do
    aggregate_failures do
      expect(bucket(request_to(path))).to eq('user-1')
      expect(bucket(request_to("#{path}.html"))).to eq('user-1')
      expect(bucket(request_to(path, signed_in: false))).to eq('192.168.0.1')
    end
  end

  it 'leaves out the page of the proposal and every other request' do
    aggregate_failures do
      { 'the page of the proposal' => request_to("#{path}/new", method: 'GET'),
        'a load of the path' => request_to(path, method: 'GET'),
        'the members page' => request_to('/org/nord/memberships'),
        'a decision' => request_to('/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/successor_proposals/' \
                                   '7c0f2b0e-4c43-9f5a-2f1c-3c1c9b102b0e/accept', method: 'PATCH') }.each do |what, request|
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
      with_test_queue_adapter { example.run }
    ensure
      Rack::Attack.cache.store = store_was
      Rack::Attack.enabled = enabled_was
    end

    it 'passes up to the limit and answers 429 past it' do
      sign_in admin
      Prosopite.pause do
        Rack::Attack::CONVERSATION_SUCCESSIONS_LIMIT.times do
          post organisation_conversation_succession_path(organisation),
               params: { conversation_succession: { candidate_id: admin.id } }
          expect(response).to have_http_status(:see_other)
        end
        post organisation_conversation_succession_path(organisation),
             params: { conversation_succession: { candidate_id: admin.id } }
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(enqueued_jobs.count { |job| job[:job] == Conversations::SuccessorProposalJob })
        .to eq(Rack::Attack::CONVERSATION_SUCCESSIONS_LIMIT)
    end
  end
end
