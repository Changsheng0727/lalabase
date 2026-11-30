# frozen_string_literal: true

require 'rails_helper'

# What:  which Rack::Attack bucket a live load of an open conversation counts
#        in (GET timeline?after=...&live=1, conversation_live_controller): the
#        bucket of the signed-in person (conversation_live/user), not the
#        bucket of the address (requests/ip).
# Why:   every post makes each open page of the conversation ask once. Ten
#        people behind one office NAT who follow a busy conversation spent the
#        shared 300 requests per 5 minutes of their address on that alone, and
#        then every request of the office answered 429, the ticket list
#        included (the avatar incident of 2026-09-08 was the same throttle).
# How:   the discriminators themselves, on requests built like the browser's.
RSpec.describe 'The throttle buckets of a live load of a conversation', type: :request do
  let(:person) { instance_double(User, id: 'user-1') }
  let(:path) { '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/timeline' }

  # Path and query as the server hands them over: MockRequest would read a
  # padded `//org` as a host and refuse a stray per cent sign.
  def request_to(address, method: 'GET', signed_in: true)
    path_info, query = address.split('?', 2)
    env = Rack::MockRequest.env_for('/', method: method, 'REMOTE_ADDR' => '192.168.0.1')
    env.merge!('PATH_INFO' => path_info, 'QUERY_STRING' => query.to_s)
    env['warden'] = instance_double(Warden::Proxy, user: signed_in ? person : nil)
    Rack::Attack::Request.new(env)
  end

  def bucket(name, request) = Rack::Attack.throttles.fetch(name).block.call(request)

  it 'counts a live load of a signed-in person in their own bucket and not in the address bucket' do
    request = request_to("#{path}?after=4&live=1")

    expect(bucket('conversation_live/user', request)).to eq('user-1')
    expect(bucket('requests/ip', request)).to be_nil
  end

  it 'gives the bucket of a person the same numbers as the bucket of an address' do
    throttle = Rack::Attack.throttles.fetch('conversation_live/user')
    by_address = Rack::Attack.throttles.fetch('requests/ip')

    expect([throttle.limit, throttle.period]).to eq([by_address.limit, by_address.period])
  end

  it 'keeps every other request in the address bucket' do
    aggregate_failures do
      { 'a click on "load new"' => request_to("#{path}?after=4"),
        'a load without a session' => request_to("#{path}?after=4&live=1", signed_in: false),
        'another value of live' => request_to("#{path}?after=4&live=10"),
        'a longer name' => request_to("#{path}?after=4&alive=1"),
        'a write to the path' => request_to("#{path}?live=1", method: 'POST'),
        'another page' => request_to('/org/nord/conversations?live=1') }.each do |what, request|
        expect(bucket('conversation_live/user', request)).to be_nil, what
        expect(bucket('requests/ip', request)).to eq('192.168.0.1'), what
      end
    end
  end

  it 'knows the path with a format and with padded slashes, as the router does' do
    aggregate_failures do
      ["#{path}.turbo_stream?live=1&after=4", "/#{path}/?live=1", "#{path}?live=1"].each do |address|
        expect(bucket('conversation_live/user', request_to(address))).to eq('user-1'), address
      end
    end
  end

  it 'reads a query Rack cannot decode as text, without raising' do
    request = request_to("#{path}?after=%&live=1")

    expect { bucket('conversation_live/user', request) }.not_to raise_error
    expect(bucket('conversation_live/user', request)).to eq('user-1')
    expect { bucket('requests/ip', request) }.not_to raise_error
  end
end
