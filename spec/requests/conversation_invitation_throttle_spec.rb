# frozen_string_literal: true

require 'rails_helper'

# What:  the Rack::Attack bucket of the writes that send invitations into a conversation
#        (conversation_invitations/user): a start that names addresses
#        (conversation[invite_emails][]) and "Erneut einladen". They count per signed-in
#        person, and every other request to those paths stays out of it.
# Why:   each of these writes mails up to Conversations::GuestInvitation::MAX_ADDRESSES
#        addresses nobody has confirmed, and every member whose role takes a seat may send
#        them. The bucket of the address (requests/ip, 300 per 5 minutes) alone would let one
#        person mail thousands of addresses an hour from the instance's sender.
# How:   the discriminator on requests built like the browser's, and the real middleware
#        with Rack::Attack switched on for the limit itself.
RSpec.describe 'The throttle bucket of conversation invitations', :ci_guard, :conversations_on, type: :request do
  let(:person) { instance_double(User, id: 'user-1') }
  let(:start_path) { '/org/nord/conversations' }
  let(:resend_path) do
    '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/invitations/7c0f2b0e-4c43-9f5a-2f1c-3c1c9b102b0e/resend'
  end

  def request_to(path, method: 'POST', params: {}, signed_in: true)
    env = Rack::MockRequest.env_for(path, method: method, params: params, 'REMOTE_ADDR' => '192.168.0.1')
    env['warden'] = instance_double(Warden::Proxy, user: signed_in ? person : nil)
    Rack::Attack::Request.new(env)
  end

  def bucket(request) = Rack::Attack.throttles.fetch('conversation_invitations/user').block.call(request)

  def start_params(emails) = { conversation: { body: 'Hallo.', invite_emails: emails } }

  it 'counts a start that invites and a resend in the bucket of the person' do
    aggregate_failures do
      expect(bucket(request_to(start_path, params: start_params(['gast@example.com'])))).to eq('user-1')
      expect(bucket(request_to(resend_path))).to eq('user-1')
      expect(bucket(request_to(resend_path, signed_in: false))).to eq('192.168.0.1')
    end
  end

  it 'leaves out a start that invites nobody and every other request to those paths' do
    aggregate_failures do
      { 'a start to people only' => request_to(start_path, params: { conversation: { body: 'Hallo.', recipient_ids: ['x'] } }),
        'blank addresses' => request_to(start_path, params: start_params(['', ' '])),
        'the list of the conversations' => request_to(start_path, method: 'GET', params: start_params(['gast@example.com'])),
        'the list above the organisations' => request_to('/conversations', params: start_params(['gast@example.com'])),
        'a reply' => request_to("#{start_path}/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/posts", params: start_params(['gast@example.com'])),
        'a load of the resend path' => request_to(resend_path, method: 'GET') }.each do |what, request|
        expect(bucket(request)).to be_nil, what
      end
    end
  end

  describe 'through the middleware' do
    let(:organisation) { create(:organisation) }
    let(:user) do
      create(:user).tap do |each|
        ActsAsTenant.with_tenant(organisation) do
          create(:membership, user: each, organisation: organisation, role: create(:role, organisation: organisation))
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

    it 'answers 429 once a person sent the most invitation writes of a period' do
      sign_in user
      # A refused write counts like one that went through: the bucket is in front of the door.
      Prosopite.pause do
        Rack::Attack::CONVERSATION_INVITATIONS_LIMIT.times do
          post organisation_conversations_path(organisation), params: start_params(['kein adresse'])
          expect(response).not_to have_http_status(:too_many_requests)
        end
        post organisation_conversations_path(organisation), params: start_params(['kein adresse'])
      end

      expect(response).to have_http_status(:too_many_requests)
    end
  end
end
