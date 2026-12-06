# frozen_string_literal: true

module MediaLimits
  # An image that is not decoded: over a ceiling, or not measurable. It is an
  # ActiveStorage::UnrepresentableError on purpose: ActiveStorage::TransformJob
  # discards those, so a refused picture is not retried and fails no job.
  # A representation route answers it with a placeholder (MediaRefusalResponse).
  #
  # The message names numbers and never a file name.
  class Refused < ActiveStorage::UnrepresentableError
    attr_reader :reason, :measurement

    def initialize(reason:, measurement: nil)
      @reason = reason
      @measurement = measurement
      super(measurement ? "#{reason}: #{measurement.width}x#{measurement.height}" : reason)
    end
  end
end
