# frozen_string_literal: true

module MediaLimits
  # What the row of a blob already says about the canvas of its image, without
  # fetching the file: for a list that hands the ORIGINAL out to a client that
  # will decode it (GET /api/v1/tickets/:id/attachments?include_embeds=true).
  # The web never does that: it asks for a variant, and the gate refuses there.
  #
  #   a refusal stands at the blob (RefusalNote)  -> its measured canvas, refused
  #   the analysis of the blob named width/height -> those, refused when they are
  #                                                  over the pixel ceiling
  #   neither                                     -> nothing known, not refused
  #
  # "Not refused" is no promise that a decode is cheap: a file nobody measured
  # yet says nothing, the analysis does not know bands or sample size (so only
  # the pixel ceiling is held against its numbers), and the metadata of a direct
  # upload is a column the uploader can write into. A client bounds its own
  # decode whatever stands here. What it gains: it need not download a picture
  # the server itself refuses, and it knows the size of the others before the
  # first byte.
  #
  # The numbers are read as data of unknown shape, like a note: two whole
  # numbers above zero, or nothing.
  KnownCanvas = Data.define(:width, :height, :refused) do
    def self.of(blob)
      standing = RefusalNote.standing(blob)
      return new(width: standing.measurement.width, height: standing.measurement.height, refused: true) if standing

      width, height = blob.metadata.values_at('width', 'height')
      return new(width: nil, height: nil, refused: false) unless [width, height].all? { |side| side.is_a?(Integer) && side.positive? }

      # One band of one byte: the least this canvas can cost, so only the pixel
      # ceiling can refuse it.
      least = Measurement.new(width: width, height: height, bands: 1, bytes_per_sample: 1)
      new(width: width, height: height, refused: MediaLimits.refusal_reason(least).present?)
    end
  end
end
