# frozen_string_literal: true

# Loads ruby-vips the way Active Storage does, and says whether libvips is there
# (ActiveStorage::VIPS_AVAILABLE). A machine without libvips still boots.
require 'active_storage/vips'

# The ONE owner of the numbers that bound what an image costs to decode, and of
# the rule that holds a file to them. The byte limits stay with the rules they
# belong to (RichTextEmbeds for images in rich texts, UserAvatar for the profile
# picture): how large a file may be is a product rule of each feature. How large
# a canvas may be is not. It is a rule of the machine that decodes it, the same
# for every feature, so it stands here once. Same single-owner idea as those
# two: a second literal of the number is two limits that drift apart.
#
# The rule is asked with the bytes, right before they are handed to the image
# library, never with what an upload or a database row says about them:
#
#   MediaLimits.admit!(path)            raises MediaLimits::Refused, or returns
#                                       what the header said
#   MediaLimits.measure(path)           what the header says, no pixel read
#   MediaLimits.refusal_reason(canvas)  nil, or why this canvas is not decoded
#
# Who asks: MediaLimits::DecodeGate for every variant Active Storage makes (a
# request, a job, the picture of a preview), and UserAvatars::CropUpload for the
# crop of a profile picture.
#
# What it bounds is the decode, not the transfer: Active Storage copies a file
# out of its storage before anybody can read its header.
#
# Guards: spec/architecture/media_limits_single_owner_spec.rb (the numbers),
# spec/architecture/image_decode_sites_guard_spec.rb (who may call an image
# library), spec/models/media_limits_spec.rb (the rule at its boundaries).
module MediaLimits
  # Pixel ceiling (width times height) for an image this application hands to
  # libvips. Bytes alone do not bound the work: a flat-colour PNG of 20000x20000
  # is a megabyte and a half on disk and took 1.9 GB of RSS on its way to a
  # thumbnail (macOS, libvips 8.18). 120 bytes of SVG declare 24000x24000 the
  # same way where libvips may load SVG; Active Storage switches that loader
  # off with the other unfuzzed ones.
  #
  # Decision 2026-12-06: 64 MP, where 50 MP stood before. A phone camera with
  # a 50 MP sensor writes up to 8192x6144, which is 50.3 million pixels: the
  # old number stood just below a picture people take, and a panorama lies
  # above it. 64 MP leaves room over both.
  MAX_PIXELS = 64_000_000

  # What a pixel is counted with: four bytes, 8-bit RGBA, the largest of the
  # usual forms. The pixel ceiling alone would take a 16-bit or a float image
  # of the same canvas at two or four times the memory.
  BUDGET_BYTES_PER_PIXEL = 4

  # The second ceiling, on the decoded size (width x height x bands x bytes per
  # sample): 256 MB. A 16-bit RGBA picture therefore ends at half the pixel
  # ceiling.
  MAX_DECODED_BYTES = MAX_PIXELS * BUDGET_BYTES_PER_PIXEL

  # Why a file is refused. The first two were measured and can be held against
  # the ceilings again later; the third means no header could be read.
  TOO_MANY_PIXELS = 'too_many_pixels'
  TOO_MANY_BYTES = 'too_many_bytes'
  UNREADABLE = 'unreadable'

  # Bytes one sample takes in each band format of libvips. A format this table
  # does not know counts as the largest.
  SAMPLE_BYTES = {
    uchar: 1, char: 1, ushort: 2, short: 2, uint: 4, int: 4, float: 4, complex: 8, double: 8, dpcomplex: 16
  }.freeze
  LARGEST_SAMPLE = SAMPLE_BYTES.values.max

  class << self
    # The canvas the file declares. Reads the header and no pixel, as the
    # analyzer of Active Storage does. A file whose header nothing here can
    # read is refused: nobody may decode what nobody could measure.
    def measure(path)
      read_header(path).first
    end

    # The same from an image somebody already opened (its header is read, its
    # pixels are not).
    def measurement_of(image)
      Measurement.new(width: image.width, height: image.height, bands: image.bands,
                      bytes_per_sample: SAMPLE_BYTES.fetch(image.format, LARGEST_SAMPLE))
    end

    # nil when the canvas may be decoded, else the reason it may not.
    def refusal_reason(measurement)
      return TOO_MANY_PIXELS if measurement.pixels > MAX_PIXELS

      TOO_MANY_BYTES if measurement.decoded_bytes > MAX_DECODED_BYTES
    end

    # The crop can reuse the admitted image to read its EXIF-oriented dimensions.
    def admit!(path)
      measurement, image = read_header(path, open_webp: block_given?)
      reason = refusal_reason(measurement)
      raise Refused.new(reason: reason, measurement: measurement) if reason

      block_given? ? yield(image) : measurement
    end

    private

    def read_header(path, open_webp: false)
      raise Refused.new(reason: UNREADABLE) unless ActiveStorage::VIPS_AVAILABLE

      webp = WebpHeader.measure(path)
      return [webp, nil] if webp && (!open_webp || refusal_reason(webp))

      begin
        # Active Storage transforms page zero. The same loader filters unsupported
        # options (e.g. page for PNG) and selects that page for multi-image HEIF.
        image = ImageProcessing::Vips::Processor.load_image(path.to_s, page: 0, access: :sequential, autorot: false)
        measurement = webp || measurement_of(image)
        measurement = HeifHeader.measure(path, measurement) if image.get('vips-loader') == 'heifload'
        [measurement, image]
      rescue ::Vips::Error
        raise Refused.new(reason: UNREADABLE)
      end
    end
  end
end
