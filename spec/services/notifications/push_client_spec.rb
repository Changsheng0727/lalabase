# frozen_string_literal: true

require 'rails_helper'
require 'socket'

# What: Notifications::PushClient, the one request the core sends to a push
#   relay: what it builds, what goes over the wire, and where the connection may
#   go.
# Why: the request is a contract with the relay (RFC 8030: TTL, Urgency, Topic,
#   no body) and the only thing that leaves the instance for a push. It must
#   carry nothing of the row but its id, follow no redirect, give up in time,
#   and connect to an address a client named only while that address is public,
#   judged again at the socket.
# How: a listener on 127.0.0.1 takes the request as the relay would and answers
#   it. In the test environment a listed host may point inward
#   (Notifications::PushEndpoint.local_hosts_allowed?), so the plain adapter
#   connects to it; production's adapter is asked through the same listener with
#   the address race stubbed to it and names resolved from a table, so no
#   example needs the network.
RSpec.describe Notifications::PushClient, :ci_guard do
  let(:row_id) { '0123abcd-4567-89ef-0123-456789abcdef' }
  let(:server) { TCPServer.new('127.0.0.1', 0) }
  let(:port) { server.addr[1] }
  let(:device_path) { "/push/v1/apns/sandbox/#{'0123456789abcdef' * 4}" }
  let(:local_endpoint) { "http://127.0.0.1:#{port}#{device_path}" }
  let(:received) { [] }
  let(:listener) { [] }

  after do
    server.close
    listener.each(&:join)
  end

  # Takes every connection until the server closes, keeps what came in and
  # answers with the replies given, one per connection, the last one again
  # (nil: reads and never answers).
  def answer_with(*replies)
    listener << Thread.new do
      loop do
        socket = server.accept
        received << read_request(socket)
        answer = replies.size > 1 ? replies.shift : replies.first
        answer ? socket.write(answer) : sleep(1)
        socket.close
      end
    rescue IOError, Errno::EBADF
      nil
    end
  end

  def read_request(socket)
    line = socket.gets.to_s.chomp
    headers = {}
    while (header = socket.gets) && header != "\r\n"
      name, value = header.chomp.split(': ', 2)
      headers[name.downcase] = value
    end
    { line: line, headers: headers, body: socket.read(headers.fetch('content-length', '0').to_i) }
  end

  def reply(status, extra = '')
    "HTTP/1.1 #{status} Answer\r\nContent-Length: 0\r\nConnection: close\r\n#{extra}\r\n"
  end

  describe '.request' do
    it 'builds a POST to the address with TTL, Urgency, Topic and no body, and sends nothing' do
      answer_with(reply(201))

      built = described_class.request(endpoint: local_endpoint, row_id: row_id)

      expect(built).to have_attributes(method: :post, url: local_endpoint, body: nil)
      expect(built.headers).to eq('TTL' => '86400', 'Urgency' => 'high',
                                  'Topic' => '0123abcd456789ef0123456789abcdef', 'Content-Length' => '0')
      expect(built.headers['Topic']).to match(/\A\h{32}\z/)
      expect(received).to be_empty
    end

    it 'gives every row a Topic of its own and the same row the same one' do
      other = '89abcdef-0123-4567-89ab-cdef01234567'

      expect(described_class.topic(row_id)).to eq(described_class.topic(row_id.dup))
      expect(described_class.topic(other)).not_to eq(described_class.topic(row_id))
    end
  end

  describe 'the request it sends' do
    it 'sends exactly the request it builds, with nothing of the row but its id, and answers the status' do
      answer_with(reply(201))

      status = described_class.call(endpoint: local_endpoint, row_id: row_id)

      expect(status).to eq(201)
      expect(received.size).to eq(1)
      request = received.first
      expect(request[:line]).to eq("POST #{device_path} HTTP/1.1")
      expect(request[:headers]).to include('ttl' => '86400', 'urgency' => 'high',
                                           'topic' => '0123abcd456789ef0123456789abcdef', 'content-length' => '0')
      expect(request[:body]).to eq('')
      # No content and no key: neither an encrypted body nor VAPID.
      expect(request[:headers].keys).not_to include('content-type', 'content-encoding', 'authorization',
                                                    'crypto-key', 'encryption')
    end

    it 'answers every other status as it came, without a retry of its own' do
      answer_with(reply(404), reply(410), reply(429), reply(503))

      statuses = Array.new(4) { described_class.call(endpoint: local_endpoint, row_id: row_id) }

      expect(statuses).to eq([404, 410, 429, 503])
      expect(received.size).to eq(4)
    end

    it 'does not follow a redirect: its status comes back and nobody else is asked' do
      answer_with(reply(301, "Location: http://127.0.0.1:#{port}/elsewhere\r\n"))

      expect(described_class.call(endpoint: local_endpoint, row_id: row_id)).to eq(301)
      expect(received.map { |request| request[:line] }).to eq(["POST #{device_path} HTTP/1.1"])
    end

    it 'opens with OPEN_TIMEOUT and reads with READ_TIMEOUT: 4 and 8 seconds' do
      answer_with(reply(201))
      allow(Faraday).to receive(:new).and_call_original

      described_class.call(endpoint: local_endpoint, row_id: row_id)

      expect(Faraday).to have_received(:new).with(request: { open_timeout: 4, read_timeout: 8 })
    end

    it 'gives up on a relay that does not answer within the read timeout' do
      stub_const("#{described_class}::READ_TIMEOUT", 0.2)
      answer_with(nil)

      expect { described_class.call(endpoint: local_endpoint, row_id: row_id) }.to raise_error(Faraday::TimeoutError)
      expect(received.size).to eq(1)
    end
  end

  # Production's adapter: the address is judged again at the socket.
  describe 'where it connects' do
    let(:raced) { [] }

    before do
      allow(Notifications::PushEndpoint).to receive(:local_hosts_allowed?).and_return(false)
      allow(Lalabase::Llm::AddressRace).to receive(:call) do |addresses:, port:, deadline:|
        raced << { addresses: addresses, port: port, deadline: deadline }
        TCPSocket.new('127.0.0.1', server.addr[1])
      end
      answer_with(reply(201))
    end

    it 'connects to the public addresses of the host and to nothing else' do
      resolve_names('push.example.com' => ['52.1.2.3'])

      status = described_class.call(endpoint: "http://push.example.com:#{port}#{device_path}", row_id: row_id)

      expect(status).to eq(201)
      expect(raced.map { |race| race[:addresses] }).to eq([['52.1.2.3']])
      expect(received.size).to eq(1)
    end

    it 'refuses a host that points inward by now, before anything is written' do
      resolve_names('push.example.com' => ['127.0.0.1'])

      expect { described_class.call(endpoint: "http://push.example.com:#{port}#{device_path}", row_id: row_id) }
        .to raise_error(Lalabase::Llm::PublicEndpointAdapter::EndpointNotPublicError)
      expect(raced).to be_empty
      expect(received).to be_empty
    end

    it 'refuses an inner address written as a number, which the plain adapter of development would take' do
      expect { described_class.call(endpoint: local_endpoint, row_id: row_id) }
        .to raise_error(Lalabase::Llm::PublicEndpointAdapter::EndpointNotPublicError)
      expect(received).to be_empty

      allow(Notifications::PushEndpoint).to receive(:local_hosts_allowed?).and_return(true)
      expect(described_class.call(endpoint: local_endpoint, row_id: row_id)).to eq(201)
      expect(received.size).to eq(1)
    end
  end
end
