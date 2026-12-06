# frozen_string_literal: true

# The values shown and counted on a merged card use one comparison per field.
# An email or phone in any visible source also determines how text entries
# under the same label compare.
#
# Additional details join by their label (.label_key). A detail without a label reaches
# here under the name of its kind in the reader's language (People::Lookup.details,
# kind_names: true), so the name of a kind in ANY language of the application is keyed by
# the kind itself: "Telefon", "Phone" and an unlabelled phone are one field, "detail:phone",
# for every reader. Keyed by the name alone, the key, the joined values, the count of a
# source and the lead followed the reader's language (at the token door the language of
# the token's owner).
#
# Entry point: detail_rules / label_key / value_key
module People
  module FieldComparison
    def self.detail_rules(cards)
      details = cards.flat_map { |card| card.fetch(:additional_details) }.select { |detail| detail[:value].present? }
      details.group_by { |detail| label_key(detail[:label]) }.transform_values do |group|
        kinds = group.pluck(:kind)
        %w[email phone].find { |kind| kinds.include?(kind) }
      end
    end

    def self.label_key(label)
      key = compact(label)
      kind_names.fetch(key, key)
    end

    # The name of every kind in every language of the application, compacted, to its kind.
    # Read once per process: the names are locale files.
    def self.kind_names
      @kind_names ||= I18n.available_locales.product(PersonDetail::KINDS).each_with_object({}) do |(locale, kind), names|
        names[compact(I18n.with_locale(locale) { PersonDetail.kind_name(kind) })] ||= kind
      end.freeze
    end
    private_class_method :kind_names

    def self.compact(label)
      label.to_s.gsub(/[[:space:]]+/, '').downcase
    end
    private_class_method :compact

    def self.value_key(kind, text)
      case kind
      when 'phone' then text.to_s.gsub(/[[:space:]]+/, '')
      when 'email' then text.to_s.gsub(/[[:space:]]+/, '').downcase
      else text.to_s.squish
      end
    end
  end
end
