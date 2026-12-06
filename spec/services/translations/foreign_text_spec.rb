# frozen_string_literal: true

require 'rails_helper'

# Whether a text is written in another language than its reader's: the guess
# behind the link "Übersetzen" at a message somebody else wrote. Made from word
# lists on this machine; no provider is asked.
#
# The tables are the measure the two numbers of the rule were set by (MIN_WORDS,
# OWN_SHARE): sentences as people write them at work, with names, product words
# and the English of a German office. Every sentence here is invented.
RSpec.describe Translations::ForeignText do
  def foreign?(text, to:)
    described_class.call(text: text, language: to)
  end

  english = [
    "Hi Anna, thanks for the welcome! I'm in and can see the core project and the command line tool.",
    'To your question: yes, linking pull requests would be useful for me. I usually connect code to tasks via the ticket number in the branch name.',
    'ok, I wrote a ticket for the linking. Maybe it is not the easiest first step into the application.',
    'Thanks, sounds good to me.',
    'Can you send me the invoice?',
    'Please check the deploy on staging, the build failed again.',
    'See you tomorrow at ten then.'
  ]
  german = [
    'Ich schaue mir das morgen an und melde mich dann bei dir.',
    'Ich habe den PR gemerged, der Deploy läuft gerade auf Staging.',
    'Können wir das Meeting auf Donnerstag verschieben?',
    'Das Ticket ist fertig, bitte einmal testen.',
    'Der Build ist rot, ich fixe das gleich im Branch feature/login.',
    'Kannst du mir bitte die Rechnung schicken?',
    'Der Review ist durch, das Feature kann live gehen, Release Notes schreibe ich noch.',
    'Alles klar, dann bis morgen um zehn.'
  ]
  others = {
    'French' => 'Bonjour, pouvez-vous me dire quand la facture sera prête ?',
    'French, a second one' => 'Merci beaucoup, nous allons regarder cela demain matin.',
    'Dutch' => 'Kunnen we morgen even bellen over de planning?',
    'Spanish' => 'Hola, ¿cuándo podemos hablar sobre el proyecto nuevo?',
    'Italian' => 'Grazie mille, ci sentiamo la settimana prossima.',
    'Polish' => 'Dzień dobry, czy możemy przesunąć spotkanie na piątek?',
    'a language without a word list (Turkish)' => 'Merhaba, toplantıyı cuma gününe erteleyebilir miyiz acaba?'
  }

  describe 'a reader who reads German' do
    english.each do |text|
      it("calls English foreign: #{text.truncate(50)}") { expect(foreign?(text, to: 'de')).to be(true) }
    end

    german.each do |text|
      it("leaves German alone: #{text.truncate(50)}") { expect(foreign?(text, to: 'de')).to be(false) }
    end

    others.each do |name, text|
      it("calls #{name} foreign") { expect(foreign?(text, to: 'de')).to be(true) }
    end
  end

  describe 'a reader who reads English' do
    german.each do |text|
      it("calls German foreign: #{text.truncate(50)}") { expect(foreign?(text, to: 'en')).to be(true) }
    end

    english.each do |text|
      it("leaves English alone: #{text.truncate(50)}") { expect(foreign?(text, to: 'en')).to be(false) }
    end

    others.each do |name, text|
      it("calls #{name} foreign") { expect(foreign?(text, to: 'en')).to be(true) }
    end
  end

  describe 'a text that carries no language' do
    # Too short to tell, whatever its words are.
    ['ok', 'Thanks!', 'ok, danke', 'Super, merci', 'Merci beaucoup Anna', '👍', '', '   '].each do |text|
      it "is foreign to nobody: #{text.inspect}" do
        expect(foreign?(text, to: 'de')).to be(false)
        expect(foreign?(text, to: 'en')).to be(false)
      end
    end

    it 'counts exactly the words: one below the least is never foreign, the least can be' do
      expect(described_class::MIN_WORDS).to eq(4)
      expect(foreign?('Please send the', to: 'de')).to be(false)
      expect(foreign?('Please send the invoice', to: 'de')).to be(true)
    end

    it 'leaves addresses out of the words' do
      addresses = 'https://example.com/please/send/the/invoice www.example.com/see/you/tomorrow anna@example.com'

      expect(foreign?(addresses, to: 'de')).to be(false)
      expect(foreign?("Danke dir, hier ist der Link: #{addresses}", to: 'de')).to be(false)
    end

    it 'answers no for what is no readable text' do
      expect(foreign?(nil, to: 'de')).to be(false)
      expect(foreign?(42, to: 'de')).to be(false)
      expect(foreign?("Please send the invoice \xFF".dup.force_encoding('UTF-8'), to: 'de')).to be(false)
    end
  end

  describe 'the language of the reader' do
    it 'knows every language a text can be translated into' do
      expect(described_class::NAMES.keys).to match_array(Translations::Languages.codes)
    end

    it 'calls nothing foreign to a language it has no word list for' do
      expect(foreign?(english.first, to: 'tr')).to be(false)
      expect(foreign?(english.first, to: nil)).to be(false)
    end
  end

  # Both signs at their edge, with counts handed in: the word lists never
  # give exactly these.
  describe 'the two signs' do
    let(:ten_words) { 'one two three four five six seven eight nine ten' }

    def counted(counts)
      allow_any_instance_of(described_class).to receive(:language_scores).and_return(Hash.new(0).merge(counts))
      foreign?(ten_words, to: 'en')
    end

    it 'is foreign when another language knows more words and the own one knows too few' do
      expect(counted(english: 6, polish: 7)).to be(true)
    end

    it 'is not foreign while no other language knows more words than the own one' do
      expect(counted(english: 6, polish: 6)).to be(false)
    end

    it 'is not foreign once the own language knows its share of the words, whatever another one knows' do
      expect(described_class::OWN_SHARE).to eq(0.7)
      expect(counted(english: 7, polish: 9)).to be(false)
    end

    it 'is foreign when no word list knows the own language at all' do
      expect(counted(french: 1)).to be(true)
    end
  end

  it 'scores the whole sample when the opening sentence is in another language' do
    text = 'Die Lieferung verzögert sich voraussichtlich bis nächste Woche. Our team has finished packing the order ' \
           'and is waiting for the carrier to confirm a new delivery date. Please tell the customer that we will ' \
           'send another update as soon as the shipment leaves the warehouse. Thank you for your patience.'
    expect(foreign?(text, to: 'de')).to be(true)
    expect(foreign?(text, to: 'en')).to be(false)
  end

  ['明日の会議は午後二時から始まります。資料を準備しておいてください。', '明天下午两点开会。请提前准备好相关材料。'].each do |message|
    it "recognizes a substantial message without spaces: #{message}" do
      expect(foreign?(message, to: 'de')).to be(true)
      expect(foreign?(message, to: 'en')).to be(true)
    end
  end

  it 'ignores short greetings and non-Latin text inside an address' do
    expect(foreign?('你好', to: 'en')).to be(false)
    expect(foreign?('https://example.com/明日の会議は午後二時から始まります', to: 'en')).to be(false)
  end

  it 'scores at most sixty words and skips the unsampled tail' do
    detector = described_class.detector
    groups = []
    allow(detector).to receive(:process_text).and_wrap_original do |original, group|
      groups << group
      original.call(group)
    end
    foreign?("#{'morgen ' * 60}unexamined", to: 'en')
    expect(groups.join(' ').split).to eq(['morgen'] * 60)
  end
end
