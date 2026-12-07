# frozen_string_literal: true

require 'rails_helper'

# The assistant's search inside one meeting text (get_meeting with query).
# What: the passages of a text where a word starts with a term of the query, with the lines
#   around them, the best first, bounded in number and size; each passage names where it
#   stands, so the caller can read on from there.
# Why: a transcript of a long meeting does not fit into one answer of the assistant. A question
#   about one topic must find its place without reading the whole text.
RSpec.describe Meetings::TextSearch do
  def search(text, query)
    described_class.call(text: text, query: query)
  end

  describe 'the query' do
    it 'splits at whitespace and keeps a quoted phrase as one term' do
      expect(described_class.terms('Budget "nächste Woche"  Mai')).to eq(['Budget', 'nächste Woche', 'Mai'])
    end

    {
      'nothing' => '',
      'whitespace' => "  \t ",
      'a term of one character' => 'a Budget',
      'too many terms' => (1..(described_class::MAX_TERMS + 1)).map { |n| "wort#{n}" }.join(' '),
      'a query that is too long' => 'x' * (described_class::MAX_QUERY_CHARS + 1),
      'no string' => 42
    }.each do |label, query|
      it "refuses #{label}" do
        expect { search('Anna: Budget', query) }.to raise_error(described_class::InvalidQuery)
      end
    end

    it 'takes the most terms it allows' do
      query = (1..described_class::MAX_TERMS).map { |n| "wort#{n}" }.join(' ')

      expect(search('wort3 steht hier', query)[:total_hits]).to eq(1)
    end
  end

  describe 'what matches' do
    it 'finds a term at the start of a word, also as the start of a longer word' do
      result = search("Anna: Die Budgetplanung steht.\nBen: Gut.", 'budget')

      expect(result[:hits].sole).to include(terms: ['budget'], text: "Anna: Die Budgetplanung steht.\nBen: Gut.")
    end

    it 'does not find a term inside a word' do
      expect(search('Anna: Das Jahresbudget steht.', 'budget')[:hits]).to be_empty
    end

    it 'ignores case, also of umlauts' do
      expect(search('Anna: ÜBERGABE am Freitag.', 'übergabe')[:total_hits]).to eq(1)
    end

    {
      'ae for ä' => ['Anna: Die naechste Woche.', 'nächste'],
      'ä for ae' => ['Anna: Die nächste Woche.', 'naechste'],
      'ss for ß' => ['Anna: Die Strasse ist zu.', 'Straße'],
      'ß for ss' => ['Anna: Die Straße ist zu.', 'strasse'],
      'ü for ue' => ['Anna: Die Übergabe.', 'uebergabe']
    }.each do |label, (text, query)|
      it "matches #{label}" do
        expect(search(text, query)[:total_hits]).to eq(1)
      end
    end

    {
      'after an underscore' => ['a: x_Budget', 1],
      'after a hyphen' => ['a: Jahres-Budget', 1],
      'after a digit' => ['a: 2Budget', 0],
      'after a letter' => ['a: xBudget', 0]
    }.each do |label, (text, count)|
      it "#{count.zero? ? 'does not take' : 'takes'} a word #{label} as the start of a word" do
        expect(search(text, 'budget')[:total_hits]).to eq(count)
      end
    end

    it 'matches a phrase across spaces, not across a line break' do
      text = "Anna: Die nächste   Woche.\nBen: nächste\nWoche"

      expect(search(text, '"nächste Woche"')[:total_hits]).to eq(1)
    end

    it 'reads the query terms literally, never as a pattern' do
      expect(search('Anna: Version (2.0) kommt.', '(2.0)')[:total_hits]).to eq(1)
      expect(search('Anna: Kosten a.b kommt.', 'a.b')[:total_hits]).to eq(1)
      expect(search('Anna: Kosten axb kommt.', 'a.b')[:total_hits]).to eq(0)
    end

    it 'finds nothing in an empty text' do
      expect(search('', 'budget')).to eq(hits: [], total_hits: 0, hits_truncated: false)
    end
  end

  describe 'the passages' do
    let(:text) do
      lines = Array.new(200) { |n| "Sprecher #{n}: Zeile #{n} ohne das Wort." }
      lines[50] = 'Anna: Hier geht es um das Budget.'
      lines[150] = 'Ben: Und hier noch einmal Budget.'
      "#{lines.join("\n")}\n"
    end

    it 'gives the line of a hit with the line before and after it, and where the passage stands' do
      hit = search(text, 'Budget')[:hits].first

      expect(hit[:text]).to eq("Sprecher 49: Zeile 49 ohne das Wort.\nAnna: Hier geht es um das Budget.\n" \
                               'Sprecher 51: Zeile 51 ohne das Wort.')
      expect(text[hit[:offset]...hit[:end_offset]]).to eq(hit[:text])
    end

    it 'lists the passages in text order' do
      offsets = search(text, 'Budget')[:hits].pluck(:offset)

      expect(offsets).to eq(offsets.sort)
      expect(offsets.size).to eq(2)
    end

    it 'leaves blank lines off the edges of a passage' do
      hit = search("a: x\n\nAnna: Budget.\n\nb: y", 'budget')[:hits].sole

      expect(hit[:text]).to eq('Anna: Budget.')
      expect(hit[:offset]).to eq(6)
    end

    it 'joins hits that stand close together into one passage' do
      close = "a: x\nAnna: Budget eins.\nBen: Budget zwei.\nc: y"

      result = search(close, 'budget')

      expect(result[:hits].sole[:text]).to eq(close)
      expect(result[:total_hits]).to eq(2)
    end

    it 'cuts a very long line around the hit instead of giving the whole line' do
      long = "Anna: #{'bla ' * 2_000}Budget#{' bla' * 2_000}"

      hit = search(long, 'budget')[:hits].sole

      expect(hit[:text]).to include('Budget')
      expect(hit[:text].length).to be <= (2 * described_class::CONTEXT_BYTES) + 'Budget'.length
      expect(long[hit[:offset]...hit[:end_offset]]).to eq(hit[:text])
    end

    it 'finds a hit at the very start and at the very end of the text' do
      result = search('Budget am Anfang und am Ende Budget', 'budget')

      expect(result[:total_hits]).to eq(2)
      expect(result[:hits].sole[:offset]).to eq(0)
    end

    it 'puts passages with more different terms first when it has to choose' do
      lines = Array.new(described_class::MAX_HITS * 3) { |n| "S#{n}: Zeile mit Budget." }
      lines[-2] = 'Anna: Budget und Termin zusammen.'
      many = lines.join("\n\n\n\n")

      result = search(many, 'budget termin')

      expect(result[:hits].size).to eq(described_class::MAX_HITS)
      expect(result[:hits].map { |hit| hit[:terms] }).to include(%w[budget termin])
      expect(result[:hits_truncated]).to be true
      expect(result[:total_hits]).to eq(lines.size + 1)
    end

    it 'keeps all passages together under the size bound' do
      stub_const("#{described_class}::MAX_TOTAL_BYTES", 2_000)
      lines = Array.new(described_class::MAX_HITS) { |n| "S#{n}: Budget #{'x' * 2_000}" }

      result = search(lines.join("\n"), 'budget')

      expect(result[:hits].sum { |hit| hit[:text].length }).to be <= 2_000
      expect(result[:hits_truncated]).to be true
    end

    it 'does not join hits into one passage beyond the passage bound' do
      dense = Array.new(500) { |n| "S#{n}: Budget." }.join("\n")

      result = search(dense, 'budget')

      expect(result[:hits]).to all(satisfy { |hit| hit[:text].length <= described_class::MAX_PASSAGE_BYTES })
    end
  end

  it 'searches a transcript of about a megabyte in a short time' do
    line = "Sprecher: Ein ganz normaler Satz über das Projekt und die Woche.\n"
    big = line * (1_000_000 / line.length)
    big += "Anna: Hier steht das Budget.\n"

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = search(big, 'budget termin "nächste Woche"')
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    expect(result[:total_hits]).to eq(1)
    expect(elapsed).to be < 1.0
  end
end
