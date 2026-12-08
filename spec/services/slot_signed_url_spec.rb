# frozen_string_literal: true

require 'rails_helper'

# What:  SlotSignedUrl signs the download address of a file so that it is the same
#        string for every call within a slot, and says when that address dies.
# Type:  Service spec (2026-12-08).
# Why:   GET /api/v1/tickets/:id/attachments names an address per row and is asked
#        again and again. Signed with expires_in, the same file had another address
#        in every answer (the expiry is stamped to the millisecond), a client that
#        keeps its downloads by address loaded every file again per call, and each
#        download counts in Rack::Attack's requests/ip: the avatar incident of
#        2026-09-07 over the API. The Disk address is signed here, because the gem
#        signs for a span only; the comparison with the gem's own address at one
#        frozen moment is what notices a gem that signs differently one day.
RSpec.describe SlotSignedUrl, :ci_guard do
  include ActiveSupport::Testing::TimeHelpers

  let(:png) { Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==') }
  let(:blob) { ActiveStorage::Blob.create_and_upload!(io: StringIO.new(png), filename: 'shot.png', content_type: 'image/png') }

  around do |example|
    ActiveStorage::Current.set(url_options: { host: 'www.example.com' }) { example.run }
  end

  describe '.expires_at' do
    let(:slot_start) { Time.utc(2026, 12, 8, 10, 5, 0) }

    it 'is the end of the next slot, from the first second of a slot to its last' do
      [slot_start, slot_start + 1.second, slot_start + 4.minutes + 59.seconds + 0.999].each do |now|
        expect(described_class.expires_at(lifetime: 5.minutes, now: now)).to eq(slot_start + 10.minutes), now.iso8601(3)
      end
      expect(described_class.expires_at(lifetime: 5.minutes, now: slot_start + 5.minutes)).to eq(slot_start + 15.minutes)
    end

    it 'leaves an address at least the lifetime and at most twice that' do
      [0, 1, 150, 299].each do |seconds|
        left = described_class.expires_at(lifetime: 5.minutes, now: slot_start + seconds) - (slot_start + seconds)
        expect(left).to be_between(5.minutes, 10.minutes), seconds.to_s
      end
    end

    it 'is a whole second in UTC' do
      moment = described_class.expires_at(lifetime: 5.minutes)

      expect(moment).to be_utc
      expect(moment.nsec).to eq(0)
    end

    it 'refuses a lifetime without a second in it' do
      expect { described_class.expires_at(lifetime: 0) }.to raise_error(ArgumentError)
    end
  end

  describe '.call' do
    # Real time on purpose: with the clock frozen even an address signed with
    # expires_in is the same twice (CLAUDE.md, "Signed Active Storage URLs in Lists").
    it 'signs the same address at different moments of a slot, where the gem signs two' do
      expires_at = described_class.expires_at(lifetime: 5.minutes)

      first = described_class.call(blob: blob, expires_at: expires_at)
      rails_first = blob.url(expires_in: 5.minutes)
      sleep 0.005
      second = described_class.call(blob: blob, expires_at: expires_at)
      rails_second = blob.url(expires_in: 5.minutes)

      expect(second).to eq(first)
      expect(rails_second).not_to eq(rails_first)
    end

    # The drift guard: payload, purpose and route are the gem's. For a type Rails
    # serves inline and for one it serves as a download only.
    it "is the gem's own address for the same moment" do
      html = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('<p>x</p>'), filename: 'page.html',
                                                    content_type: 'text/html', identify: false)
      expect(html.forced_disposition_for_serving).to eq(:attachment)

      freeze_time do
        [blob, html].each do |file|
          expect(described_class.call(blob: file, expires_at: 5.minutes.from_now))
            .to eq(file.url(expires_in: 5.minutes)), file.filename.to_s
        end
      end
    end

    it 'signs an address under the Disk route, the file name last' do
      url = URI.parse(described_class.call(blob: blob, expires_at: 5.minutes.from_now))

      expect([url.scheme, url.host, url.query]).to eq(['http', 'www.example.com', nil])
      expect(url.path).to match(%r{\A/rails/active_storage/disk/[^/]+/shot\.png\z})
    end

    it 'needs the url options of the request' do
      ActiveStorage::Current.set(url_options: nil) do
        expect { described_class.call(blob: blob, expires_at: 5.minutes.from_now) }.to raise_error(ArgumentError)
      end
    end

    # Another service signs its own address, for what is left of the span.
    it 'asks a service that is not the Disk service for the rest of the span' do
      allow(blob).to receive_messages(service: instance_double(ActiveStorage::Service),
                                      url: 'https://bucket.example.com/key')

      freeze_time do
        expect(described_class.call(blob: blob, expires_at: 7.minutes.from_now)).to eq('https://bucket.example.com/key')
        expect(blob).to have_received(:url).with(expires_in: 7.minutes)
      end
    end
  end
end

# The address opens the file until expires_at and not after it.
RSpec.describe SlotSignedUrl, :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:png) { Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==') }

  it 'opens the file until expires_at, without any credential, and not after it' do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(png), filename: 'shot.png', content_type: 'image/png')
    expires_at = described_class.expires_at(lifetime: 5.minutes)
    path = ActiveStorage::Current.set(url_options: { host: 'www.example.com' }) do
      URI.parse(described_class.call(blob: blob, expires_at: expires_at)).path
    end

    travel_to(expires_at - 1.second) { get path }
    expect(response).to have_http_status(:ok)
    expect(response.body.b).to eq(png.b)
    travel_to(expires_at + 1.second) { get path }
    expect(response).to have_http_status(:not_found)
  end
end
