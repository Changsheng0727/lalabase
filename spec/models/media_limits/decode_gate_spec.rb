# frozen_string_literal: true

require 'rails_helper'

# What:  MediaLimits::DecodeGate stands in front of ActiveStorage::Variation#transform:
#        a file over a ceiling never reaches the image library, by whichever way the
#        variant was asked for.
# Type:  Model spec. Needs libvips.
# Why:   Every variant Active Storage makes goes through that one method: a request, a
#        TransformJob, the warm job of the rich texts, the variant of a preview's picture.
#        A gate there needs no list of callers.
RSpec.describe MediaLimits::DecodeGate do
  let(:organisation) { create(:organisation) }
  let(:eight_by_eight) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png') }
  let(:blob) do
    ActiveStorage::Blob.create_and_upload!(io: eight_by_eight.open, filename: 'picture.png', content_type: 'image/png')
  end
  let(:variation) { ActiveStorage::Variation.wrap(resize_to_limit: [4, 4]) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  describe 'at the variation itself' do
    it 'propagates errors raised by the consumer of a completed WebP variant' do
      path = Rails.root.join('spec/fixtures/files/landscape.webp')
      expect { path.open { |file| variation.transform(file) { raise Vips::Error, 'output error' } } }
        .to raise_error(Vips::Error, 'output error')
    end

    it 'checks the encoded canvas of a cropped AVIF on both ceilings' do
      # The ordinary 8x8 source has a 4x4 visible crop.
      path = Rails.root.join('spec/fixtures/files/media_cropped.avif')
      expect(Vips::Image.new_from_file(path.to_s).width).to eq(4)
      stub_const('MediaLimits::MAX_PIXELS', 63)
      expect(ImageProcessing::Vips).not_to receive(:source)
      expect { path.open { |file| variation.transform(file) } }
        .to raise_error(MediaLimits::Refused, /too_many_pixels: 8x8/)

      stub_const('MediaLimits::MAX_PIXELS', 64)
      stub_const('MediaLimits::MAX_DECODED_BYTES', 191)
      expect { path.open { |file| variation.transform(file) } }
        .to raise_error(MediaLimits::Refused, /too_many_bytes: 8x8/)
    end

    it 'transforms an admitted cropped AVIF at its visible dimensions' do
      path = Rails.root.join('spec/fixtures/files/media_cropped.avif')
      stub_const('MediaLimits::MAX_PIXELS', 64)
      stub_const('MediaLimits::MAX_DECODED_BYTES', 192)
      path.open do |file|
        ActiveStorage::Variation.new(format: :png).transform(file) do |output|
          expect(Vips::Image.new_from_file(output.path)).to have_attributes(width: 4, height: 4)
        end
      end
    end

    it 'lets a file at the ceiling through to the image library' do
      stub_const('MediaLimits::MAX_PIXELS', 8 * 8)

      sides = eight_by_eight.open do |file|
        variation.transform(file) { |output| Vips::Image.new_from_file(output.path).then { |image| [image.width, image.height] } }
      end

      expect(sides).to eq([4, 4])
    end

    it 'refuses a file over the ceiling before the library sees it' do
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)
      expect(ImageProcessing::Vips).not_to receive(:source)

      expect { eight_by_eight.open { |file| variation.transform(file) { raise 'decoded' } } }
        .to raise_error(MediaLimits::Refused)
    end

    it 'refuses a file without a readable header instead of letting the library fail on it' do
      expect(ImageProcessing::Vips).not_to receive(:source)

      Tempfile.create(['picture', '.png']) do |file|
        file.write('not a picture at all')
        file.flush

        expect { variation.transform(file) { raise 'decoded' } }
          .to raise_error(MediaLimits::Refused) { |refusal| expect(refusal.reason).to eq('unreadable') }
      end
    end

    it 'holds with the transformer that changes nothing as well' do
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)
      allow(ActiveStorage).to receive(:variant_transformer).and_return(ActiveStorage::Transformers::NullTransformer)

      expect { eight_by_eight.open { |file| variation.transform(file) { raise 'handed on' } } }
        .to raise_error(MediaLimits::Refused)
    end
  end

  describe 'on every way to a variant' do
    before { stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1) }

    it 'stops the job Active Storage runs for a declared variant, which discards the refusal' do
      expect(ImageProcessing::Vips).not_to receive(:source)

      expect { ActiveStorage::TransformJob.perform_now(blob, resize_to_limit: [4, 4]) }.not_to raise_error

      expect(ActiveStorage::VariantRecord.count).to eq(0)
      expect(blob.reload.metadata).to include('lalabase_media')
    end

    it 'stops the variant of the picture a previewer made' do
      pdf = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('%PDF-1.4 x'), filename: 'paper.pdf',
                                                   content_type: 'application/pdf', identify: false)
      pdf.preview_image.attach(io: eight_by_eight.open, filename: 'paper.png', content_type: 'image/png')
      allow(ActiveStorage::Previewer::PopplerPDFPreviewer).to receive(:accept?) { |candidate| candidate.content_type == 'application/pdf' }
      expect(ImageProcessing::Vips).not_to receive(:source)

      expect { pdf.representation(resize_to_limit: [4, 4]).processed }.to raise_error(MediaLimits::Refused)

      expect(pdf.preview_image.blob.reload.metadata).to include('lalabase_media')
    end

    it 'stops a variant made without a variant record' do
      allow(ActiveStorage).to receive(:track_variants).and_return(false)
      variant = blob.variant(resize_to_limit: [4, 4])
      expect(variant).to be_a(ActiveStorage::Variant)
      expect(ImageProcessing::Vips).not_to receive(:source)

      expect { variant.processed }.to raise_error(MediaLimits::Refused)

      expect(blob.reload.metadata).to include('lalabase_media')
    end
  end
end
