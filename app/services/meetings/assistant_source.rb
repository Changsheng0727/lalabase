# frozen_string_literal: true

# Bounded meeting source text for the assistant's ticket suggestion runs.
module Meetings
  # Source preparation for ticket suggestion runs (Actors::StartTicketSuggestionRun,
  # Meetings::TicketSuggestionService): notes and transcript cut at MAX_TEXT_CHARS, with a
  # checksum per source. The assistant's get_meeting no longer reads through this since
  # 2026-12-07: it reads in pages and searches (Lalabase::Tools::GetMeeting).
  class AssistantSource
    MAX_TEXT_CHARS = 8_000

    def self.call(raw:)
      text = Meeting.strip_frontmatter(raw).to_s
      {
        text_format: 'markdown', text_status: text.present? ? 'available' : 'empty',
        text_length: text.length, text_truncated: text.length > MAX_TEXT_CHARS,
        text: text.length > MAX_TEXT_CHARS ? "#{text[0, MAX_TEXT_CHARS]}\n\n…[truncated]" : text
      }
    end

    def self.metadata(source:)
      source.except(:text).merge(sha256: Digest::SHA256.hexdigest(source.fetch(:text)))
    end
  end
end
