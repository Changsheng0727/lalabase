# frozen_string_literal: true

require 'faraday/net_http'

# Sends one push to the Web Push address of a subscription (RFC 8030): a POST
# without a body and without VAPID, so it tells the receiver that there is
# something new and nothing about what. Asked by Notifications::PushDeliveryJob,
# which has checked everything else before.
#
# The request, and nothing else (.request builds it without sending):
#
#   POST <endpoint>
#   TTL: 86400            how long a relay may hold the push (seconds)
#   Urgency: high
#   Topic: <row id>       the id of the inbox row without dashes, 32 characters:
#                         a later push about the same row replaces this one
#   Content-Length: 0     no body
#
# Answers the status of the reply; what it means is the job's business. A
# redirect is not followed (Faraday follows none without its middleware): it
# comes back as its status. Open timeout OPEN_TIMEOUT (the name lookup
# included), read timeout READ_TIMEOUT; a timeout or a connection that fails
# raises Faraday's errors.
#
# The address names a device. It goes into the request and nowhere else: no
# log line, no error text of this class repeats it.
#
# The connection goes through Lalabase::Llm::PublicEndpointAdapter, which
# resolves the host for every request and connects only to public addresses,
# so a name that pointed outward when the client named it and points inward
# now is refused at the socket (EndpointNotPublicError, before anything is
# written). Only where Notifications::PushEndpoint lets a listed host point
# inward (development and test, a relay on the developer's machine) does the
# plain adapter connect.
#
# Entry point: call
module Notifications
  class PushClient
    OPEN_TIMEOUT = 4
    READ_TIMEOUT = 8
    # Seconds a relay may keep a push it cannot deliver yet (RFC 8030, TTL).
    TIME_TO_LIVE = 86_400
    URGENCY = 'high'

    Request = Data.define(:method, :url, :headers, :body)

    # @return [Integer] the status the receiver answered
    def self.call(endpoint:, row_id:)
      new(endpoint: endpoint, row_id: row_id).call
    end

    # The request #call sends, built and not sent.
    # @return [Request]
    def self.request(endpoint:, row_id:)
      new(endpoint: endpoint, row_id: row_id).request
    end

    # The Topic of a row: its id without the dashes.
    def self.topic(row_id)
      row_id.to_s.delete('-')
    end

    def initialize(endpoint:, row_id:)
      @endpoint = endpoint
      @row_id = row_id
    end

    def request
      Request.new(method: :post, url: @endpoint, body: nil,
                  headers: { 'TTL' => TIME_TO_LIVE.to_s, 'Urgency' => URGENCY, 'Topic' => self.class.topic(@row_id),
                             'Content-Length' => '0' })
    end

    def call
      built = request
      connection.run_request(built.method, built.url, built.body, built.headers).status
    end

    private

    def connection
      Faraday.new(request: { open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT }) do |faraday|
        faraday.adapter(adapter)
      end
    end

    def adapter
      Notifications::PushEndpoint.local_hosts_allowed? ? :net_http : Lalabase::Llm::PublicEndpointAdapter
    end
  end
end
