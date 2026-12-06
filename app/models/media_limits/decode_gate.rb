# frozen_string_literal: true

module MediaLimits
  # The gate in front of every variant: prepended to ActiveStorage::Variation
  # (config/initializers/active_storage_media_limits.rb), whose #transform is
  # the one place Active Storage hands a file to the image library. A variant
  # asked for by a request, made by a job, or cut from the picture of a preview
  # all pass here, whichever transformer the engine chose.
  #
  # It measures the file it is handed, at that moment: not the content type,
  # not the size an analysis stored, not what a client wrote into the metadata.
  # A file over a ceiling, or one whose header cannot be read, raises
  # MediaLimits::Refused before the library sees it.
  module DecodeGate
    def transform(file)
      MediaLimits.admit!(file.path)
      transformed = false
      begin
        super do |output|
          transformed = true
          yield output
        end
      rescue ::Vips::Error
        # A WebP header can be readable even if the decoder rejects the body.
        # Errors from storing or consuming completed output belong to the caller.
        raise if transformed || !WebpHeader.measure(file.path)

        raise Refused.new(reason: UNREADABLE)
      end
    end
  end
end
