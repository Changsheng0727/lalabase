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

    # Web and mail addresses: letters that are no words of any language.
    ADDRESSES = %r{\S+://\S+|\bwww\.\S+|\S+@\S+}
    # A word: letters, with an apostrophe inside ("I'm", "l'heure").
    WORD = /\p{L}+(?:['’]\p{L}+)*/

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

      words = words_of(@text)
      return false if words.size < MIN_WORDS

      # The gem stops counting once one language leads by far. The leader is
      # then the reader's own (not foreign) or it is not, with the own one at
      # half of it or less: both signs read the same as on the whole text.
      known = self.class.detector.process_text(words.join(' '))
      own = known[@own]
      others = known.except(@own).values.max.to_i
      others > own && own < words.size * OWN_SHARE
    end

    private

    def words_of(text)
      return [] unless text.is_a?(String) && text.valid_encoding?

      text.gsub(ADDRESSES, ' ').scan(WORD).first(MAX_WORDS)
    end
  end
end
