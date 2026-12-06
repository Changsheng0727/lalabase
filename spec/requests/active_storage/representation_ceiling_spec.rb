# frozen_string_literal: true

require 'rails_helper'

# What:  An image above the pixel ceiling is never decoded for a variant. Whoever asks
#        for one, through either representation route, is led to a placeholder picture,
#        and the blob remembers the refusal, so a second request does not fetch the file
#        again.
# Type:  Request spec (security guard). Needs libvips.
# Why:   Bytes do not bound what a decode costs: a file of a few kilobytes can declare a
#        canvas of gigabytes. A representation link needs no session
#        (embed_link_expiry_spec.rb), so the first request for a variant is the decode.
#        The ceiling therefore stands where the file is handed to the image library
#        (MediaLimits::DecodeGate), not where it was uploaded.
#
# The pictures are real: an 8x8 PNG (64 pixels) against a ceiling of 63 or 64, and a
# flat PNG of 9000x9000 made on the spot against the real ceiling.
RSpec.describe 'The pixel ceiling at the representation routes', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:eight_by_eight) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }
  let(:blob) do
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(eight_by_eight), filename: 'picture.png',
                                           content_type: 'image/png')
  end
  let(:thumbnail) { { resize_to_limit: [4, 4] } }
  let(:placeholder) { %r{/assets/media/preview_unavailable-\h+\.svg\z} }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def redirect_route(blob, transformations = thumbnail)
    rails_storage_redirect_path(blob.variant(transformations))
  end

  def proxy_route(blob, transformations = thumbnail)
    rails_storage_proxy_path(blob.variant(transformations))
  end

  def note(blob)
    blob.reload.metadata['lalabase_media']
  end

  # Counts how often a request fetched the file of a blob from the storage service.
  def downloads_during
    count = 0
    subscriber = ActiveSupport::Notifications.subscribe(/service_(download|streaming_download)\.active_storage/) { count += 1 }
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'one pixel over the ceiling' do
    before { stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1) }

    it 'leads the redirect route to the placeholder and lets nobody cache the answer' do
      get redirect_route(blob)

      expect(response).to have_http_status(:found)
      expect(response.location).to match(placeholder)
      expect(response.headers['Cache-Control']).to eq('no-store')
    end

    it 'leads the proxy route to the placeholder the same way' do
      get proxy_route(blob)

      expect(response).to have_http_status(:found)
      expect(response.location).to match(placeholder)
      expect(response.headers['Cache-Control']).to eq('no-store')
    end

    it 'hands the file to no image library and stores no variant' do
      expect(ImageProcessing::Vips).not_to receive(:source)

      get redirect_route(blob)

      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end

    it 'notes the refusal at the blob, with what it measured' do
      get redirect_route(blob)

      expect(note(blob)).to include('reason' => 'too_many_pixels', 'width' => 8, 'height' => 8)
    end

    it 'does not fetch the file again for a second request, on either route' do
      expect(downloads_during { get redirect_route(blob) }).to eq(1)

      expect(downloads_during { get redirect_route(blob) }).to eq(0)
      expect(downloads_during { get proxy_route(blob, resize_to_limit: [2, 2]) }).to eq(0)
      expect(response.location).to match(placeholder)
    end

    it 'asks for no session, as the routes never did' do
      get redirect_route(blob)

      expect(response.location).not_to include('sign_in')
    end

    it 'leaves the record the file hangs on untouched' do
      project = create(:project, organisation: organisation)
      ticket = create(:ticket, project: project, organisation: organisation)
      document = create(:ticket_document, :with_png, ticket: ticket, organisation: organisation)
      document.ticket_document_file.attach(io: StringIO.new(eight_by_eight), filename: 'picture.png',
                                           content_type: 'image/png')
      before_request = [document.reload.updated_at, ticket.reload.updated_at]

      travel_to(1.hour.from_now) { get redirect_route(document.ticket_document_file.blob) }

      expect(note(document.ticket_document_file.blob)).to be_present
      expect([document.reload.updated_at, ticket.reload.updated_at]).to eq(before_request)
    end

    it 'serves the picture again once the ceiling takes it, without anybody clearing the note' do
      get redirect_route(blob)
      expect(response.location).to match(placeholder)

      stub_const('MediaLimits::MAX_PIXELS', 8 * 8)
      get redirect_route(blob)

      expect(response.location).to include('/rails/active_storage/disk/')
      expect(ActiveStorage::VariantRecord.count).to eq(1)
    end
  end

  describe 'exactly at the ceiling' do
    before { stub_const('MediaLimits::MAX_PIXELS', 8 * 8) }

    it 'serves the variant through the redirect route' do
      get redirect_route(blob)

      expect(response).to have_http_status(:found)
      expect(response.location).to include('/rails/active_storage/disk/')
      expect(note(blob)).to be_nil
    end

    it 'serves the variant through the proxy route' do
      get proxy_route(blob)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('image/png')
    end
  end

  describe 'a variant made before the ceiling was lowered' do
    it 'is served as long as nothing was refused for its blob' do
      blob.variant(thumbnail).processed
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)

      expect(downloads_during { get redirect_route(blob) }).to eq(0)

      expect(response.location).to include('/rails/active_storage/disk/')
      expect(note(blob)).to be_nil
    end

    it 'is no longer served once another size of the same picture was refused' do
      blob.variant(thumbnail).processed
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)

      get redirect_route(blob, resize_to_limit: [2, 2])
      get redirect_route(blob)

      expect(response.location).to match(placeholder)
    end
  end

  describe 'the bytes decide, not what the upload claims' do
    it 'serves the placeholder when an admitted WebP header has no readable body' do
      header = Rails.root.join('spec/fixtures/files/landscape.webp').binread(30)
      image = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(header), filename: 'picture.webp',
                                                     content_type: 'image/webp', identify: false)
      get redirect_route(image)

      expect(response.location).to match(placeholder)
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end

    it 'refuses a real picture of 81 megapixels at the real ceiling, 79 KB on disk' do
      flat = Vips::Image.black(9000, 9000).write_to_buffer('.png')
      large = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(flat), filename: 'picture.png',
                                                     content_type: 'image/png')
      expect(ImageProcessing::Vips).not_to receive(:source)

      get redirect_route(large)

      expect(flat.bytesize).to be < 100.kilobytes
      expect(response.location).to match(placeholder)
      expect(note(large)).to include('reason' => 'too_many_pixels', 'width' => 9000, 'height' => 9000)
    end

    it 'ignores a small size the client wrote into the metadata' do
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)
      blob.update_columns(metadata: blob.metadata.merge('width' => 1, 'height' => 1))

      get redirect_route(blob)

      expect(response.location).to match(placeholder)
    end

    it 'takes a note the client wrote for no more than what its numbers say' do
      forged = { 'rule' => MediaLimits::RefusalNote::RULE, 'reason' => 'too_many_pixels', 'width' => 1, 'height' => 1,
                 'bands' => 3, 'bytes_per_sample' => 1 }
      blob.update_columns(metadata: blob.metadata.merge('lalabase_media' => forged))

      get redirect_route(blob)

      expect(response.location).to include('/rails/active_storage/disk/')
    end
  end

  describe 'a file no image library can read' do
    let(:garbage) do
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new('not a picture at all'), filename: 'picture.png',
                                             content_type: 'image/png', identify: false)
    end

    it 'gets the placeholder instead of an error page' do
      get redirect_route(garbage)

      expect(response).to have_http_status(:found)
      expect(response.location).to match(placeholder)
    end

    it 'writes no note: nothing was measured that a later rule could be held against' do
      get redirect_route(garbage)

      expect(note(garbage)).to be_nil
    end
  end
end
