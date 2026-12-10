# frozen_string_literal: true

# May a client name this address as its push address (Web Push, RFC 8030)? The
# one owner of that question, asked when a subscription is saved
# (Actors::SavePushSubscription). The address is a secret, it names the
# device: neither the answer nor a refusal repeats it.
#
# An address passes when it is
#   * a text of at most MAX_LENGTH characters that parses as a URL,
#   * https, with a host,
#   * without a user part, a query or a fragment,
#   * on a host of LALABASE_PUSH_HOSTS (Lalabase::InstanceSettings.push_hosts):
#     an entry `host` takes the https port only, an entry `host:port` that port,
#   * on a host whose every address is public (Lalabase::PublicAddress). Only in
#     development and test may a listed host point inward, so a relay on the
#     developer's machine can be named (.local_hosts_allowed?). The core has no
#     other way past that check in development: an AI endpoint of an operator
#     credential skips it in every environment, which is no model for an
#     address a client sends.
#
# Asked again at send time by whoever posts to the address: DNS can point
# inward by then.
#
# Entry point: call
module Notifications
  class PushEndpoint
    MAX_LENGTH = 1024
    HTTPS_PORT = 443
    # Seconds the host lookup may take. A host that does not answer in time is
    # refused like one that points inward.
    LOOKUP_TIMEOUT = 3

    # endpoint: the address as stored (scheme and host in lower case), or nil.
    # reason: nil, or why it was refused (a key of services.notifications.push_endpoint).
    Result = Data.define(:endpoint, :reason) do
      def valid? = reason.nil?
    end

    def self.call(endpoint:, hosts: Lalabase::InstanceSettings.push_hosts, local_hosts_allowed: local_hosts_allowed?)
      new(hosts: hosts, local_hosts_allowed: local_hosts_allowed).check(endpoint)
    end

    # Development and test only. A seam for the specs, which ask the production
    # rule as well.
    def self.local_hosts_allowed?
      Rails.env.local?
    end

    def initialize(hosts:, local_hosts_allowed:)
      @hosts = hosts
      @local_hosts_allowed = local_hosts_allowed
    end

    def check(value)
      uri = parse(value)
      return refuse(:unreadable) unless uri
      return refuse(:not_https) unless uri.is_a?(URI::HTTPS)
      return refuse(:unreadable) if uri.host.blank?
      return refuse(:user_part) if uri.userinfo
      return refuse(:query) if uri.query
      return refuse(:fragment) if uri.fragment
      return refuse(:host_not_allowed) unless listed?(uri)
      return refuse(:not_public) unless @local_hosts_allowed || public_host?(uri.hostname)

      Result.new(endpoint: uri.to_s, reason: nil)
    end

    private

    def parse(value)
      return nil unless value.is_a?(String) && value.valid_encoding? && value.length <= MAX_LENGTH && value.present?

      URI.parse(value).normalize
    rescue URI::InvalidURIError
      nil
    end

    def listed?(uri)
      host = uri.host.downcase
      forms = ["#{host}:#{uri.port}"]
      forms << host if uri.port == HTTPS_PORT
      @hosts.intersect?(forms)
    end

    def public_host?(hostname)
      Lalabase::PublicAddress.public?(hostname, timeout: LOOKUP_TIMEOUT)
    end

    def refuse(reason)
      Result.new(endpoint: nil, reason: reason)
    end
  end
end
