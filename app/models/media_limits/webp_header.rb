# frozen_string_literal: true

module MediaLimits
  # libvips prepares a full RGBA canvas even when asked only for a WebP header.
  # All three WebP layouts put the canvas dimensions within the first 30 bytes.
  # https://developers.google.com/speed/webp/docs/riff_container
  module WebpHeader
    module_function

    def measure(path)
      header = File.binread(path, 30)
      return unless header&.start_with?('RIFF') && header.byteslice(8, 4) == 'WEBP'

      dimensions = case header.byteslice(12, 4)
                   when 'VP8 ' then lossy_dimensions(header)
                   when 'VP8L' then lossless_dimensions(header)
                   when 'VP8X' then extended_dimensions(header)
                   end
      raise Refused.new(reason: UNREADABLE) unless dimensions&.all?(&:positive?)

      Measurement.new(width: dimensions.first, height: dimensions.last, bands: 4, bytes_per_sample: 1)
    end

    # VP8 key frame: sync code and two little-endian 14-bit dimensions.
    def lossy_dimensions(header)
      return unless header.bytesize == 30 && header.byteslice(23, 3) == "\x9d\x01\x2a".b

      header.byteslice(26, 4).unpack('v2').map { |value| value & 0x3fff }
    end
    private_class_method :lossy_dimensions

    # VP8L packs width - 1 and height - 1 into adjacent 14-bit fields.
    def lossless_dimensions(header)
      return unless header.bytesize >= 25 && header.getbyte(20) == 0x2f

      bits = header.unpack1('@21V')
      [(bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1]
    end
    private_class_method :lossless_dimensions

    # The extended header gives the whole canvas, including for animations.
    def extended_dimensions(header)
      return unless header.bytesize == 30

      [24, 27].map do |offset|
        low, middle, high = header.byteslice(offset, 3).bytes
        1 + low + (middle << 8) + (high << 16)
      end
    end
    private_class_method :extended_dimensions
  end
end
