# frozen_string_literal: true

module MediaLimits
  # What the header of an image says about its canvas: enough to know what a
  # decode would cost, and all that a refusal remembers about a file
  # (MediaLimits::RefusalNote keeps it at the blob).
  Measurement = Data.define(:width, :height, :bands, :bytes_per_sample) do
    # Reads a measurement back from what was kept. nil for anything that is
    # not four whole numbers above zero: a note stands in a column a client
    # can write into, so it is read as data of unknown shape.
    def self.from_note(note)
      return unless note.is_a?(Hash)

      values = members.map { |field| note[field.to_s] }
      new(*values) if values.all? { |value| value.is_a?(Integer) && value.positive? }
    end

    def pixels = width * height

    def decoded_bytes = pixels * bands * bytes_per_sample

    def to_note = to_h.stringify_keys
  end
end
