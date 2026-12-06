# frozen_string_literal: true

# The values shown and counted on a merged card use one comparison per field.
# An email or phone in any visible source also determines how text entries
# under the same label compare.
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
      label.to_s.gsub(/[[:space:]]+/, '').downcase
    end

    def self.value_key(kind, text)
      case kind
      when 'phone' then text.to_s.gsub(/[[:space:]]+/, '')
      when 'email' then text.to_s.gsub(/[[:space:]]+/, '').downcase
      else text.to_s.squish
      end
    end
  end
end
