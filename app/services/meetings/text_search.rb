# frozen_string_literal: true

# Finds the passages of one meeting text that hold the words of a query, for the assistant's
# get_meeting (query). A long transcript does not fit into one answer of the assistant, so a
# question about one topic searches first and reads on from a passage (its offset is the one
# Meetings::TextPage takes).
#
# * Terms: the query split at whitespace, a phrase in double quotes stays one term; 1 to
#   MAX_TERMS terms of at least MIN_TERM_CHARS characters each. Anything else raises
#   InvalidQuery: the caller answers it as invalid input.
# * Match: a term where a word STARTS (a prefix: "Budget" finds "Budgetplanung", not
#   "Jahresbudget"), case-insensitive, and "ä"/"ö"/"ü"/"ß" also as "ae"/"oe"/"ue"/"ss" and the
#   other way round. A word starts where no letter, mark or digit stands before it, the rule of
#   Meetings::TermReplacement (not \b). The words of a phrase match across spaces and tabs
#   inside one line. Words, not meanings: "Kosten" does not find "Budget".
# * Passage: the line of a hit with the line before and after it, each cut CONTEXT_BYTES
#   around the hit, blank lines at the edges left off. Passages that overlap join while the
#   joined one stays within MAX_PASSAGE_BYTES; past that the next starts where the last ended.
# * Choice: the passages with more DIFFERENT terms first, then in text order, at most MAX_HITS
#   and MAX_TOTAL_BYTES together; returned in text order. `total_hits` counts every match,
#   `hits_truncated` says that passages were left out.
#
# The work runs on byte offsets: Ruby finds the n-th character of a UTF-8 text by counting
# from its start, and a transcript can be a megabyte with thousands of matches. Only the
# passages handed out are counted in characters (`offset`, `end_offset`: code points, as
# Meetings::TextPage counts them). A cut by bytes moves to the next character boundary.
#
# Entry point: call, terms
module Meetings
  class TextSearch
    InvalidQuery = Class.new(ArgumentError)

    MAX_TERMS = 8
    MIN_TERM_CHARS = 2
    MAX_QUERY_CHARS = 200
    MAX_HITS = 20
    CONTEXT_BYTES = 300
    MAX_PASSAGE_BYTES = 1_500
    MAX_TOTAL_BYTES = 16_000

    WORD_START = "(?<!#{TermReplacement::WORD_CHARACTER})".freeze
    # Each side of a pair stands for the other; the query is folded to the left side first.
    FOLDS = { 'ae' => 'ä', 'oe' => 'ö', 'ue' => 'ü', 'ss' => 'ß' }.freeze
    FOLD_TOKEN = /ae|oe|ue|ss|[[:blank:]]+|./m

    Passage = Struct.new(:start, :stop, :terms, keyword_init: true)

    def self.call(text:, query:)
      new(text: text, query: query).call
    end

    # The terms of a query, or InvalidQuery.
    def self.terms(query)
      raise InvalidQuery, 'query must be text' unless query.is_a?(String)
      raise InvalidQuery, "query is longer than #{MAX_QUERY_CHARS} characters" if query.length > MAX_QUERY_CHARS

      terms = query.scan(/"([^"]*)"|(\S+)/).map { |quoted, bare| (quoted || bare).strip }.reject(&:empty?)
      raise InvalidQuery, 'query has no words' if terms.empty?
      raise InvalidQuery, "query has more than #{MAX_TERMS} words" if terms.size > MAX_TERMS
      raise InvalidQuery, "each word needs at least #{MIN_TERM_CHARS} characters" if terms.any? { |t| t.length < MIN_TERM_CHARS }

      terms
    end

    def self.pattern_for(term)
      folded = term.downcase(:fold).tr('äöü', "\u0000\u0001\u0002")
                   .gsub("\u0000", 'ae').gsub("\u0001", 'oe').gsub("\u0002", 'ue')
      body = folded.scan(FOLD_TOKEN).map do |token|
        if FOLDS.key?(token) then "(?:#{token}|#{FOLDS[token]})"
        elsif token.match?(/\A[[:blank:]]+\z/) then '[[:blank:]]+'
        else Regexp.escape(token)
        end
      end
      Regexp.new("#{WORD_START}#{body.join}", Regexp::IGNORECASE)
    end
    private_class_method :pattern_for

    def initialize(text:, query:)
      @text = text.to_s
      @terms = self.class.terms(query)
    end

    def call
      matches = @terms.flat_map { |term| matches_of(term) }.sort_by(&:first)
      passages = join(matches.map { |start, stop, term| passage_around(start, stop, term) })
      chosen = choose(passages)
      {
        hits: chosen.sort_by(&:start).map { |passage| hit(passage) },
        total_hits: matches.size,
        hits_truncated: chosen.size < passages.size
      }
    end

    private

    def matches_of(term)
      pattern = self.class.send(:pattern_for, term)
      found = []
      position = 0
      while (match = @text.byteindex(pattern, position) && Regexp.last_match)
        from, to = match.byteoffset(0)
        found << [from, to, term]
        position = to
      end
      found
    end

    def passage_around(from, to, term)
      line_start = line_start_at(from)
      line_stop = line_stop_at(to)
      before = line_start.zero? ? line_start : line_start_at(line_start - 1)
      after = line_stop >= @text.bytesize ? line_stop : line_stop_at(line_stop + 1)
      low = from - CONTEXT_BYTES
      high = to + CONTEXT_BYTES
      start = [before, line_start].find { |candidate| candidate >= low } || char_boundary(low)
      stop = [after, line_stop].find { |candidate| candidate <= high } || char_boundary(high)
      start, stop = trim_blank_edges(start, stop)
      Passage.new(start: start, stop: stop, terms: [term])
    end

    def line_start_at(position)
      cut = position.zero? ? nil : @text.byterindex("\n", position - 1)
      cut ? cut + 1 : 0
    end

    def line_stop_at(position)
      @text.byteindex("\n", position) || @text.bytesize
    end

    # The first character boundary at or after a byte position.
    def char_boundary(position)
      position = position.clamp(0, @text.bytesize)
      position += 1 while position < @text.bytesize && (@text.getbyte(position) & 0xC0) == 0x80
      position
    end

    def trim_blank_edges(start, stop)
      start += 1 while start < stop && @text.getbyte(start) == 10
      stop -= 1 while stop > start && @text.getbyte(stop - 1) == 10
      [start, stop]
    end

    def join(passages)
      passages.each_with_object([]) do |passage, joined|
        last = joined.last
        if last.nil? || passage.start >= last.stop
          joined << passage
        elsif passage.stop <= last.stop
          last.terms |= passage.terms
        elsif passage.stop - last.start <= MAX_PASSAGE_BYTES
          last.stop = passage.stop
          last.terms |= passage.terms
        else
          passage.start = last.stop
          passage.start, passage.stop = trim_blank_edges(passage.start, passage.stop)
          joined << passage
        end
      end
    end

    def choose(passages)
      total = 0
      ranked = passages.each_with_index.sort_by { |passage, index| [-passage.terms.size, index] }.map(&:first)
      ranked.each_with_object([]) do |passage, chosen|
        break chosen if chosen.size >= MAX_HITS

        size = passage.stop - passage.start
        next if total + size > MAX_TOTAL_BYTES

        total += size
        chosen << passage
      end
    end

    def hit(passage)
      offset = @text.byteslice(0, passage.start).length
      text = @text.byteslice(passage.start, passage.stop - passage.start)
      { offset: offset, end_offset: offset + text.length, terms: @terms & passage.terms, text: text }
    end
  end
end
