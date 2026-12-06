# frozen_string_literal: true

require 'rails_helper'

# What:  The rule that holds an image to the ceilings of MediaLimits, at its boundaries:
#        what the header of a file says, and when a canvas is refused.
# Type:  Model spec. Needs libvips.
# Why:   Bytes do not bound what a decode costs, so the rule is asked with the header of
#        the file itself, before any pixel is read. Two ceilings: pixels, and the decoded
#        size (a 16-bit picture of the same canvas costs twice the memory).
#
# The pictures are real and small; the ceilings are moved to them with stub_const.
RSpec.describe MediaLimits do
  let(:eight_by_eight) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').to_s }

  # An 8x8 picture written for this example: bands and sample format as asked.
  def picture(bands:, format:, suffix: '.png')
    file = Tempfile.new(['picture', suffix])
    image = (Vips::Image.black(8, 8, bands: bands) + 1).cast(format)
    image = image.copy(interpretation: :rgb16) if format == :ushort
    image.write_to_file(file.path)
    file
  end

  describe '.measure' do
    it 'reads width, height, bands and sample size from the header' do
      expect(described_class.measure(eight_by_eight))
        .to eq(MediaLimits::Measurement.new(width: 8, height: 8, bands: 3, bytes_per_sample: 1))
    end

    it 'counts a 16-bit sample as two bytes and the alpha band as a band' do
      file = picture(bands: 4, format: :ushort)

      expect(described_class.measure(file.path))
        .to eq(MediaLimits::Measurement.new(width: 8, height: 8, bands: 4, bytes_per_sample: 2))
    ensure
      file&.close!
    end

    it 'reads the stored frame of a rotated picture: the product is the same either way' do
      measurement = described_class.measure(Rails.root.join('spec/fixtures/files/avatar_rotated.jpg').to_s)

      expect([measurement.width, measurement.height]).to eq([12, 8])
    end

    it 'opens the file once, for sequential reading: the header is all it asks of it' do
      opened = []
      allow(Vips::Image).to receive(:new_from_file).and_wrap_original do |original, *args, **options|
        opened << options
        original.call(*args, **options)
      end

      described_class.measure(eight_by_eight)

      expect(opened).to eq([{ access: :sequential }])
    end

    it 'selects page zero with the HEIF loader, as Active Storage does' do
      # Two ordinary AVIF images. The 8x8 second image is marked primary.
      path = Rails.root.join('spec/fixtures/files/media_collection.avif').to_s
      expect(described_class.measure(path)).to have_attributes(width: 12, height: 8)
    end

    it 'refuses HEIF when the native library cannot report the encoded dimensions' do
      stub_const('MediaLimits::HeifHeader::Native::AVAILABLE', false)
      path = Rails.root.join('spec/fixtures/files/media_cropped.avif')

      expect { described_class.admit!(path) }.to raise_error(MediaLimits::Refused, 'unreadable')
      expect(described_class.admit!(eight_by_eight).pixels).to eq(64)
    end

    it 'refuses a file whose header no loader reads' do
      file = Tempfile.new(['picture', '.png'])
      file.write('not a picture at all')
      file.flush

      expect { described_class.measure(file.path) }
        .to raise_error(MediaLimits::Refused) { |refusal| expect(refusal.reason).to eq('unreadable') }
    ensure
      file&.close!
    end

    it 'refuses an SVG: Active Storage switches that loader off, so nothing here can measure one' do
      expect { described_class.measure(Rails.root.join('spec/fixtures/files/avatar_bomb.svg').to_s) }
        .to raise_error(MediaLimits::Refused) { |refusal| expect(refusal.reason).to eq('unreadable') }
    end

    it 'refuses everything where libvips is missing, without touching it' do
      stub_const('ActiveStorage::VIPS_AVAILABLE', false)
      expect(Vips::Image).not_to receive(:new_from_file)

      expect { described_class.measure(eight_by_eight) }
        .to raise_error(MediaLimits::Refused) { |refusal| expect(refusal.reason).to eq('unreadable') }
    end
  end

  describe '.admit!' do
    it 'takes a picture exactly at the pixel ceiling' do
      stub_const('MediaLimits::MAX_PIXELS', 8 * 8)

      expect(described_class.admit!(eight_by_eight).pixels).to eq(64)
    end

    it 'refuses one pixel over it, with what it measured' do
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)

      expect { described_class.admit!(eight_by_eight) }.to raise_error(MediaLimits::Refused) do |refusal|
        expect(refusal.reason).to eq('too_many_pixels')
        expect(refusal.measurement.to_note).to eq('width' => 8, 'height' => 8, 'bands' => 3, 'bytes_per_sample' => 1)
      end
    end

    it 'takes a picture exactly at the ceiling of the decoded size' do
      stub_const('MediaLimits::MAX_DECODED_BYTES', 8 * 8 * 3)

      expect(described_class.admit!(eight_by_eight).decoded_bytes).to eq(192)
    end

    it 'refuses one byte over it' do
      stub_const('MediaLimits::MAX_DECODED_BYTES', (8 * 8 * 3) - 1)

      expect { described_class.admit!(eight_by_eight) }
        .to raise_error(MediaLimits::Refused) { |refusal| expect(refusal.reason).to eq('too_many_bytes') }
    end

    it 'refuses a 16-bit picture under the pixel ceiling that an 8-bit one of the same canvas passes' do
      stub_const('MediaLimits::MAX_PIXELS', 8 * 8)
      stub_const('MediaLimits::MAX_DECODED_BYTES', 8 * 8 * 4)
      eight_bit = picture(bands: 4, format: :uchar)
      sixteen_bit = picture(bands: 4, format: :ushort)

      expect(described_class.admit!(eight_bit.path).decoded_bytes).to eq(256)
      expect { described_class.admit!(sixteen_bit.path) }
        .to raise_error(MediaLimits::Refused) { |refusal| expect(refusal.reason).to eq('too_many_bytes') }
    ensure
      eight_bit&.close!
      sixteen_bit&.close!
    end

    it 'is an error Active Storage already knows: a job discards it, nothing retries it' do
      expect(MediaLimits::Refused.ancestors).to include(ActiveStorage::UnrepresentableError)
    end
  end

  describe 'WebP canvas admission' do
    let(:source) { Vips::Image.black(8, 6, bands: 3) }
    let(:opaque) { Rails.root.join('spec/fixtures/files/landscape.webp') }

    it 'reads lossy, lossless and extended WebP dimensions without opening a native image' do
      encodings = {
        'VP8 ' => opaque.binread,
        'VP8L' => source.webpsave_buffer(lossless: true, strip: true),
        'VP8X' => source.bandjoin(128).webpsave_buffer(strip: true)
      }
      stub_const('MediaLimits::MAX_PIXELS', 47)
      expect(Vips::Image).not_to receive(:new_from_file)

      encodings.each do |chunk, bytes|
        expect(bytes.byteslice(12, 4)).to eq(chunk)
        Tempfile.create('picture') do |file|
          File.binwrite(file.path, bytes)
          expect { described_class.admit!(file.path) }.to raise_error(MediaLimits::Refused) { |refusal|
            expect(refusal.measurement).to have_attributes(width: 8, height: 6, bands: 4, bytes_per_sample: 1)
          }
        end
      end
    end

    it 'counts the RGBA allocation for an opaque WebP at the byte ceiling' do
      stub_const('MediaLimits::MAX_DECODED_BYTES', 8 * 6 * 4)
      expect(described_class.admit!(opaque).decoded_bytes).to eq(192)

      stub_const('MediaLimits::MAX_DECODED_BYTES', 191)
      expect(Vips::Image).not_to receive(:new_from_file)
      expect { described_class.admit!(opaque) }.to raise_error(MediaLimits::Refused, /too_many_bytes/)
    end

    it 'refuses a truncated WebP header before opening it' do
      Tempfile.create('picture') do |file|
        File.binwrite(file.path, opaque.binread(22))
        expect(Vips::Image).not_to receive(:new_from_file)
        expect { described_class.admit!(file.path) }.to raise_error(MediaLimits::Refused, 'unreadable')
      end
    end

    it 'checks WebP before Active Storage analyzes it and preserves metadata for admitted images' do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(opaque.binread), filename: 'picture.webp')
      blob.analyze
      expect(blob.metadata).to include('width' => 8, 'height' => 6)

      stub_const('MediaLimits::MAX_PIXELS', 47)
      expect(Vips::Image).not_to receive(:new_from_file)
      expect(ActiveStorage::Analyzer::ImageAnalyzer::Vips.new(blob).metadata).to eq({})
    end
  end

  describe 'the ceilings' do
    it 'derive the decoded size from the pixel ceiling at four bytes a pixel' do
      expect(MediaLimits::MAX_DECODED_BYTES).to eq(MediaLimits::MAX_PIXELS * 4)
    end

    it 'take a 64 megapixel photograph as 8-bit RGB and as RGBA' do
      [3, 4].each do |bands|
        canvas = MediaLimits::Measurement.new(width: 8000, height: 8000, bands: bands, bytes_per_sample: 1)

        expect(described_class.refusal_reason(canvas)).to be_nil
      end
    end

    it 'end a 16-bit RGBA picture at half the pixel ceiling' do
      half = MediaLimits::Measurement.new(width: 8000, height: 4000, bands: 4, bytes_per_sample: 2)
      one_row_more = MediaLimits::Measurement.new(width: 8000, height: 4001, bands: 4, bytes_per_sample: 2)

      expect(described_class.refusal_reason(half)).to be_nil
      expect(described_class.refusal_reason(one_row_more)).to eq('too_many_bytes')
    end

    it 'count a sample format the table does not know as the largest' do
      unknown = instance_double(Vips::Image, width: 8, height: 8, bands: 1, format: :something_new)

      expect(described_class.measurement_of(unknown).bytes_per_sample).to eq(16)
    end
  end

  describe MediaLimits::Measurement do
    it 'comes back from the note it wrote' do
      canvas = described_class.new(width: 8, height: 6, bands: 3, bytes_per_sample: 1)

      expect(described_class.from_note(canvas.to_note)).to eq(canvas)
    end

    it 'reads anything else as no measurement' do
      good = { 'width' => 8, 'height' => 6, 'bands' => 3, 'bytes_per_sample' => 1 }

      [nil, 'text', [], {}, good.except('bands'), good.merge('width' => '8'), good.merge('height' => 0),
       good.merge('bands' => -1), good.merge('bytes_per_sample' => 1.5), good.merge('width' => [8])].each do |note|
        expect(described_class.from_note(note)).to be_nil, note.inspect
      end
    end
  end
end
