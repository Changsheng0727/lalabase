# frozen_string_literal: true

require 'rails_helper'

# What: Notifications::PushEndpoint, the one rule for an address a client names
#   as its push address, and Lalabase::InstanceSettings.push_hosts, the list it
#   reads.
# Why: the core posts to that address. Only https on a listed host, without a
#   user part, a query or a fragment, and on a host that leads to public
#   addresses only, except in development and test, where a listed host may be
#   local so a relay on the developer's machine can be named.
#   Every refusal has its counter-test in the same example.
RSpec.describe Notifications::PushEndpoint do
  let(:hosts) { ['push.example.com'] }
  let(:device) { format('%064x', 1) }
  let(:valid) { "https://push.example.com/push/v1/apns/production/#{device}" }

  def check(value, hosts: self.hosts, local_hosts_allowed: false)
    described_class.call(endpoint: value, hosts: hosts, local_hosts_allowed: local_hosts_allowed)
  end

  it 'accepts https on a listed host and hands back the address with scheme and host in lower case' do
    result = check("HTTPS://Push.Example.COM:443/push/v1/apns/production/#{device}")

    expect(result).to be_valid
    expect(result.endpoint).to eq(valid)
  end

  {
    not_https: 'http://push.example.com/push/v1/apns/production/%s',
    user_part: 'https://someone@push.example.com/push/v1/apns/production/%s',
    query: 'https://push.example.com/push/v1/apns/production/%s?a=1',
    fragment: 'https://push.example.com/push/v1/apns/production/%s#a',
    host_not_allowed: 'https://push.example.org/push/v1/apns/production/%s',
    unreadable: 'https://push.example.com/push v1/%s'
  }.each do |reason, template|
    it "refuses #{reason} without naming the address, and accepts the valid one" do
      result = check(format(template, device))

      expect(result).not_to be_valid
      expect(result.reason).to eq(reason)
      expect(result.endpoint).to be_nil
      expect(check(valid)).to be_valid
    end
  end

  it 'refuses what is no text, no URL or too long, and accepts the valid address' do
    [nil, 42, ['https://push.example.com/'], { 'a' => 'b' }, '', ' ', 'https:///x',
     "https://push.example.com/#{'a' * described_class::MAX_LENGTH}", "https://push.example.com/\xFF".b.force_encoding('UTF-8')]
      .each { |value| expect(check(value).reason).to eq(:unreadable), "expected #{value.inspect.first(40)} refused" }
    expect(check('push.example.com').reason).to eq(:not_https)
    expect(check(valid)).to be_valid
  end

  it 'takes a listed host on the https port only, unless the entry names its port' do
    on_port = "https://push.example.com:8443/push/v1/apns/production/#{device}"
    expect(check(on_port).reason).to eq(:host_not_allowed)

    expect(check(on_port, hosts: ['push.example.com:8443'])).to be_valid
    expect(check(valid, hosts: ['push.example.com:443'])).to be_valid
  end

  describe 'a host that leads to an inner address' do
    it 'is refused under the production rule, and a public one passes' do
      resolve_names('push.example.com' => ['10.0.0.5'])
      expect(check(valid).reason).to eq(:not_public)

      resolve_names('push.example.com' => ['203.0.113.20'])
      expect(check(valid)).to be_valid
    end

    it 'is refused when one of its addresses is inner, or when it does not resolve' do
      resolve_names('push.example.com' => ['203.0.113.20', '127.0.0.1'])
      expect(check(valid).reason).to eq(:not_public)

      resolve_names('push.example.com' => [])
      expect(check(valid).reason).to eq(:not_public)

      resolve_names('push.example.com' => ['203.0.113.20'])
      expect(check(valid)).to be_valid
    end

    it 'is accepted for a listed host while local hosts are allowed (development and test)' do
      local = "https://localhost:3103/push/v1/apns/sandbox/#{device}"
      expect(check(local, hosts: ['localhost:3103']).reason).to eq(:not_public)

      expect(check(local, hosts: ['localhost:3103'], local_hosts_allowed: true)).to be_valid
      expect(check(local, hosts: ['push.example.com'], local_hosts_allowed: true).reason).to eq(:host_not_allowed)
    end
  end

  describe '.local_hosts_allowed?' do
    it 'is true in development and test and false in production' do
      expect(described_class.local_hosts_allowed?).to be(true) # this run is the test environment

      %w[development test].each do |name|
        allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(name))
        expect(described_class.local_hosts_allowed?).to be(true)
      end
      %w[production staging].each do |name|
        allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(name))
        expect(described_class.local_hosts_allowed?).to be(false)
      end
    end
  end

  describe Lalabase::InstanceSettings, '.push_hosts' do
    it 'is the project relay without the variable, and the listed hosts with it' do
      expect(described_class.push_hosts({})).to eq(['push.lalabase.com'])
      expect(described_class.push_hosts('LALABASE_PUSH_HOSTS' => ' ')).to eq(['push.lalabase.com'])

      expect(described_class.push_hosts('LALABASE_PUSH_HOSTS' => 'Push.Example.com, localhost:3103,,push.example.com'))
        .to eq(['push.example.com', 'localhost:3103'])
    end
  end
end
