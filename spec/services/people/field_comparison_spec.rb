# frozen_string_literal: true

require 'rails_helper'

# What: People::FieldComparison.label_key, the key a merged card joins additional details
#   by and names a field with ("detail:<key>").
# Why: a detail without a label is shown under the name of its kind in the reader's
#   language. Joined by that name, the key, the joined values, the count of a source and
#   so the lead depended on the language of the reader (and at the token door on the
#   language of the token's owner). The name of a kind in any language of the application
#   is the kind itself.
RSpec.describe People::FieldComparison do
  describe '.label_key' do
    it 'keys the name of a kind in every language of the application by the kind' do
      keys = I18n.available_locales.flat_map do |locale|
        PersonDetail::KINDS.map { |kind| [kind, described_class.label_key(I18n.t("views.organisations.people.details.kinds.#{kind}", locale: locale))] }
      end

      expect(keys).to all(satisfy { |kind, key| key == kind })
    end

    it 'keys a kind name written another way the same, and nothing else by a kind' do
      expect(%w[Telefon TELEFON Phone phone].map { |label| described_class.label_key(label) }).to all(eq('phone'))
      expect([' E-Mail ', 'e-mail', 'Email', "E\u00a0Mail"].map { |label| described_class.label_key(label) })
        .to eq(%w[email email email email])
      expect(['Web address', 'Webadresse'].map { |label| described_class.label_key(label) }).to eq(%w[url url])
      expect(%w[Mobil Lager Telefonzentrale].map { |label| described_class.label_key(label) }).to eq(%w[mobil lager telefonzentrale])
      expect(described_class.label_key('Lager  Nord')).to eq('lagernord')
    end
  end
end
