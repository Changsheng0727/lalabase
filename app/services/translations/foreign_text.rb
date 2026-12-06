# frozen_string_literal: true

# Whether a text is written in another language than the one its reader reads
# in: the question behind the translate button at a message somebody else
# wrote. Answered on this machine, from word lists (the whatlanguage gem); no
# provider is asked, so a text reaches one only on its reader's click.
#
# A guess, and built to be wrong on the quiet side: it says "foreign" only for
# a text of at least MIN_WORDS words in which another language knows more words
# than the reader's own AND the reader's own knows fewer than OWN_SHARE of them.
# The word lists are noisy (the Polish one knows most short English words), so
# either sign alone would call a reader's own language foreign now and then.
# Substantial Han or Kana text can be recognized by script before counting words.
# A short text ("ok, danke", "Thanks!") is never foreign: two words carry no
# language. Addresses are left out before the words are counted.
#
# What a wrong answer costs: a missing button at a foreign message, or a button
# at a message in the reader's own language, whose translation answers the text
# unchanged (Translations::Draft tells the model so).
#
# Entry point: .call(text:, language:) returns true or false. `language` is a
# code of Translations::Languages; any other code is never foreign to anything.
module Translations
  class ForeignText
    # Code => the gem's name of the language, for every language a reader can
    # read in (the codes of Translations::Languages).
    NAMES = {
      'en' => :english, 'de' => :german, 'fr' => :french, 'es' => :spanish,
      'it' => :italian, 'nl' => :dutch, 'pl' => :polish
    }.freeze
    # The languages a text is held against: those above and the neighbours a
    # message is likely to be written in.
    COMPARED = (NAMES.values + %i[portuguese danish swedish norwegian]).freeze

    MIN_WORDS = 4
    # A text in the reader's language: its word list knows at least this share
    # of the words. Measured on the sentences of the spec: own language 0.73 and
    # more, another language 0.67 and less.
    OWN_SHARE = 0.7
    # More words say nothing new, and a long message should cost what a short
    # one does.
    MAX_WORDS = 60

    # Bound even an unbroken word or a sequence of URLs. Each Han or Kana
    # character is one sample unit in scripts that do not mark word boundaries.
    MAX_SAMPLE_CHARS = 6_000
    CJK = /[\p{Han}\p{Hiragana}\p{Katakana}]/
    MIN_CJK_CHARACTERS = 8
    LETTER = /[\p{L}&&[^\p{Han}\p{Hiragana}\p{Katakana}]]/
    WORD = /#{CJK}|#{LETTER}+(?:['’]#{LETTER}+)*/

    LOAD = Mutex.new

    def self.call(text:, language:)
      new(text: text, language: language).call
    end

    # One detector for the process. The gem reads its word lists at the first
    # use into a class variable without a lock: built here under one, a second
    # thread never meets half of them.
    def self.detector
      @detector || LOAD.synchronize { @detector ||= WhatLanguage.new(*COMPARED).tap(&:languages) }
    end

    def initialize(text:, language:)
      @text = text
      @own = NAMES[language.to_s]
    end

    def call
      return false unless @own

      cjk, words = sample.partition { |word| CJK.match?(word) }
      return true if cjk.size >= MIN_CJK_CHARACTERS && cjk.size >= words.size
      return false if words.size < MIN_WORDS

      known = language_scores(words)
      own = known[@own]
      others = known.except(@own).values.max.to_i
      others > own && own < words.size * OWN_SHARE
    end

    private

    # The gem can stop at an early leader after eight words. Score groups of
    # four independently so every sampled word contributes to the same totals.
    def language_scores(words)
      words.each_slice(4).with_object(Hash.new(0)) do |group, totals|
        self.class.detector.process_text(group.join(' ')).each { |name, count| totals[name] += count }
      end
    end

    def sample
      return [] unless @text.is_a?(String)

      prefix = @text[0, MAX_SAMPLE_CHARS]
      return [] unless prefix.valid_encoding?

      words = []
      prefix.scan(/\S+/) do |token|
        next if token.include?('://') || token.include?('@') || token.match?(/\bwww\./i)

        token.scan(WORD) do |word|
          words << word
          return words if words.size == MAX_WORDS
        end
      end
      words
    end
  end
end
