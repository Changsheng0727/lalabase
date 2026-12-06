# frozen_string_literal: true

module MediaLimits
  # Remembers at the blob that an image was refused, so the next request for a
  # variant of it is refused at once: without fetching the file from storage
  # again, and whichever variant is asked for. Prepended to #processed of
  # ActiveStorage::VariantWithRecord and ActiveStorage::Variant
  # (config/initializers/active_storage_media_limits.rb), so a request and a
  # job go the same way.
  #
  # The note stands in blob.metadata under KEY and holds what was measured: the
  # rule number, the reason, width, height, bands, bytes per sample. It holds
  # no verdict. Whether it still refuses is asked of the ceilings every time
  # (MediaLimits.refusal_reason), so:
  #
  # * a raised ceiling takes the picture again without anybody clearing a note;
  # * a note a client wrote into the metadata of its own upload refuses that
  #   upload when its numbers are over a ceiling and does nothing otherwise. It
  #   can never admit: the gate measures the bytes whatever the note says;
  # * a note that is lost costs one more measurement. The analysis of a blob
  #   writes the whole column and may drop it; the note is a cache.
  #
  # Only a refusal that was measured is noted. A file no header could be read
  # from has no numbers to hold against a later rule, and a note without them
  # could only be lifted by hand. It is fetched and refused again each time.
  #
  # A preview needs no note of its own: what is decoded there is the picture
  # the previewer made, a blob with a variant like any other.
  #
  # A change of what a note means (its fields, how they are read) raises RULE:
  # every older note then counts as none.
  module RefusalNote
    KEY = 'lalabase_media'
    RULE = 3

    # ActiveSupport::Notifications event of a refusal that is new: one per
    # note written, and one per file that could not be read. The payload and
    # the log line hold numbers, the reason, the blob's id, key, content type
    # and byte size, never a file name.
    EVENT = 'refusal.media_limits'

    def processed
      standing = RefusalNote.standing(blob)
      raise standing if standing

      begin
        super
      rescue Refused => e
        RefusalNote.keep(blob, e)
        raise
      end
    end

    class << self
      # The refusal that stands at this blob under the ceilings of this moment,
      # or nil.
      def standing(blob)
        note = blob.metadata[KEY]
        return unless note.is_a?(Hash) && note['rule'] == RULE

        measurement = Measurement.from_note(note)
        reason = measurement && MediaLimits.refusal_reason(measurement)
        Refused.new(reason: reason, measurement: measurement) if reason
      end

      # Writes the note for a fresh refusal and announces it. Never raises: the
      # note is a cache, and a write that fails must leave the refusal what it
      # is, the answer to this request.
      def keep(blob, refusal)
        announce(blob, refusal) if refusal.measurement.nil? || write(blob, note_for(refusal))
      rescue ActiveRecord::ActiveRecordError => e
        Rails.error.report(e, handled: true, severity: :warning, source: 'media_limits.refusal_note',
                              context: { blob_id: blob.id })
      end

      private

      def note_for(refusal)
        refusal.measurement.to_note.merge('rule' => RULE, 'reason' => refusal.reason)
      end

      # true when the note is new at the row. Reads the row again under its
      # lock and merges, so what an analysis wrote in between stays; writes the
      # column alone, so no callback touches the records the file hangs on.
      # FOR NO KEY UPDATE: a variant record of the same blob can be written
      # meanwhile.
      def write(blob, note)
        ActiveRecord::Base.connected_to(role: ActiveRecord.writing_role) do
          ActiveStorage::Blob.transaction do
            row = ActiveStorage::Blob.lock('FOR NO KEY UPDATE').find_by(id: blob.id)
            fresh = row.present? && row.metadata[KEY] != note
            row.update_columns(metadata: row.metadata.merge(KEY => note)) if fresh
            fresh
          end
        end
      end

      def announce(blob, refusal)
        facts = facts_of(blob, refusal)
        ActiveSupport::Notifications.instrument(EVENT, facts)
        Rails.logger.warn("[MediaLimits] image not decoded: #{facts.map { |name, value| "#{name}=#{value}" }.join(' ')}")
      end

      def facts_of(blob, refusal)
        { reason: refusal.reason, **refusal.measurement.to_h,
          max_pixels: MAX_PIXELS, max_decoded_bytes: MAX_DECODED_BYTES,
          blob_id: blob.id, blob_key: blob.key, content_type: blob.content_type, byte_size: blob.byte_size }
      end
    end
  end
end
