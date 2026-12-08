# frozen_string_literal: true

require 'rails_helper'

# What:  MediaLimits::KnownCanvas says what the row of a blob already tells about the
#        canvas of its image, and whether the server refuses to decode it.
# Type:  Model spec (2026-12-08). Reads no file.
# Why:   GET /api/v1/tickets/:id/attachments?include_embeds=true hands the ORIGINAL of
#        an embedded image to a client that decodes it for a screen. The web is behind
#        the gate (a variant, or a placeholder); a client of the API was told nothing
#        and ran a 400-megapixel PNG of 1.5 MB into its own memory. So the row names
#        the canvas and the refusal. Both are read from a column an uploader can
#        write into, so nothing here may raise on its shape or admit a picture.
RSpec.describe MediaLimits::KnownCanvas do
  let(:organisation) { create(:organisation) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def blob_with(metadata)
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new('x'), filename: 'shot.png', content_type: 'image/png',
                                           identify: false, metadata: metadata)
  end

  def note(**fields)
    { MediaLimits::RefusalNote::KEY => { 'rule' => MediaLimits::RefusalNote::RULE, 'reason' => MediaLimits::TOO_MANY_PIXELS,
                                         'width' => 8, 'height' => 8, 'bands' => 3, 'bytes_per_sample' => 1 }.merge(fields.stringify_keys) }
  end

  it 'names the canvas the analysis wrote, not refused under the ceiling' do
    expect(described_class.of(blob_with('width' => 1024, 'height' => 768)))
      .to eq(described_class.new(width: 1024, height: 768, refused: false))
  end

  it 'refuses an analysed canvas over the pixel ceiling, and takes the one exactly at it' do
    stub_const('MediaLimits::MAX_PIXELS', 8 * 8)

    expect(described_class.of(blob_with('width' => 8, 'height' => 8)).refused).to be(false)
    expect(described_class.of(blob_with('width' => 9, 'height' => 8)))
      .to eq(described_class.new(width: 9, height: 8, refused: true))
  end

  it 'names the measured canvas of a standing refusal, also without an analysis' do
    stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)

    expect(described_class.of(blob_with(note))).to eq(described_class.new(width: 8, height: 8, refused: true))
  end

  # The note knows bands and sample size, the analysis does not: a 16-bit RGBA
  # picture under the pixel ceiling is refused for its decoded bytes.
  it 'takes the refusal of a note over what the analysis alone would say' do
    stub_const('MediaLimits::MAX_PIXELS', 8 * 8)
    stub_const('MediaLimits::MAX_DECODED_BYTES', 8 * 8 * 4)
    metadata = note(bands: 4, bytes_per_sample: 2, reason: MediaLimits::TOO_MANY_BYTES).merge('width' => 8, 'height' => 8)

    expect(described_class.of(blob_with(metadata)).refused).to be(true)
    expect(described_class.of(blob_with('width' => 8, 'height' => 8)).refused).to be(false)
  end

  # Other numbers in the note than in the analysis, so the row shows which one it read.
  it 'reads a note that refuses no longer as none: the analysed canvas counts' do
    expect(described_class.of(blob_with(note.merge('width' => 1024, 'height' => 768))))
      .to eq(described_class.new(width: 1024, height: 768, refused: false))
  end

  it 'knows nothing of a file nobody measured, and refuses nothing for it' do
    expect(described_class.of(blob_with({}))).to eq(described_class.new(width: nil, height: nil, refused: false))
  end

  # The numbers go out as JSON to a client that reads them into a whole number of
  # its own; an uploader can write any size into the column. A side too large to
  # name is still held against the pixel ceiling, like any side the analysis wrote.
  it 'names no side above the largest a client can hold, still refuses it, and takes the largest' do
    largest = described_class::LARGEST_SIDE

    expect(described_class.of(blob_with('width' => largest + 1, 'height' => 1)))
      .to eq(described_class.new(width: nil, height: nil, refused: true))
    expect(described_class.of(blob_with('width' => 1, 'height' => 10**30)))
      .to eq(described_class.new(width: nil, height: nil, refused: true))
    expect(described_class.of(blob_with('width' => largest, 'height' => 1)))
      .to eq(described_class.new(width: largest, height: 1, refused: true))
  end

  it 'keeps the refusal of a note whose sides are too large to name, without them' do
    expect(described_class.of(blob_with(note(width: 10**30))))
      .to eq(described_class.new(width: nil, height: nil, refused: true))
  end

  it 'reads numbers of another shape as nothing known' do
    [{ 'width' => '1024', 'height' => 768 }, { 'width' => 0, 'height' => 768 }, { 'width' => -5, 'height' => 5 },
     { 'width' => 10.5, 'height' => 10 }, { 'width' => [1], 'height' => { 'a' => 1 } }, { 'width' => 1024 }].each do |metadata|
      expect(described_class.of(blob_with(metadata)))
        .to eq(described_class.new(width: nil, height: nil, refused: false)), metadata.inspect
    end
  end
end
