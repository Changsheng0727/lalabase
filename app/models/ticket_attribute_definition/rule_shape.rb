# frozen_string_literal: true

class TicketAttributeDefinition
  # The shape of the two rule columns of a ticket field, `visibility_rules` and
  # `validation_rules`. The model's validation and the readers (#visible_for?,
  # #required_for?, #strictly_required?) both ask here, so what may be saved and what is
  # read cannot drift apart.
  #
  # Each column is a hash. Of the keys the code reads:
  # * `ticket_type` and `has_attribute` are a text;
  # * `attribute_equals` and `required_if` are a condition: a hash with `attribute` as a
  #   text and `value` as what the attribute is compared with (`==`): null (the attribute
  #   is not set), a scalar (a text, a number, true or false), or a list of scalars (the
  #   whole value of a multiselect);
  # * `required` is true or false, or the text the form of a field sends for them (the
  #   model stores the text as true or false, a row stored earlier may still hold it);
  # * the number keys (`min`, `max`, `min_value`, `max_value`, `min_length`, `max_length`)
  #   are a scalar: the form sends them as texts.
  # Keys the code does not read are left alone: no reader looks at them.
  #
  # A rule of another shape is not saved, and one stored anyway counts as not set. The
  # readers make one exception: a `required_if` stored in another shape (anything but
  # null) is a condition that cannot hold (TicketAttributeDefinition#required_for?).
  #
  # Entry point: .valid_column?, .readable, .flag_set?
  module RuleShape
    SCALAR = ->(value) { value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false }
    TEXT = ->(value) { value.is_a?(String) }
    FLAG = ->(value) { [true, false, 'true', 'false'].include?(value) }
    COMPARED = ->(value) { value.nil? || SCALAR.call(value) || (value.is_a?(Array) && value.all?(&SCALAR)) }
    CONDITION = lambda do |value|
      next false unless value.is_a?(Hash)

      value = value.stringify_keys
      TEXT.call(value['attribute']) && value.key?('value') && COMPARED.call(value['value'])
    end

    NUMBER_KEYS = %w[min max min_value max_value min_length max_length].freeze

    SHAPES = {
      'visibility_rules' => {
        'ticket_type' => TEXT,
        'has_attribute' => TEXT,
        'attribute_equals' => CONDITION
      }.freeze,
      'validation_rules' => {
        'required' => FLAG,
        'required_if' => CONDITION,
        **NUMBER_KEYS.index_with { SCALAR }
      }.freeze
    }.freeze

    # Whether a column holds only rules of their shape.
    def self.valid_column?(column, rules)
      rules.is_a?(Hash) && rules.all? { |key, value| fits?(column, key, value) }
    end

    # The rules of a column as the readers take them: a column that is no hash is empty,
    # and a rule of another shape is left out.
    def self.readable(column, rules)
      return {} unless rules.is_a?(Hash)

      rules.select { |key, value| fits?(column, key, value) }
    end

    # Whether a `required` flag of its shape is set: true, or the text the form sends for it.
    def self.flag_set?(value)
      [true, 'true'].include?(value)
    end

    def self.fits?(column, key, value)
      shape = SHAPES.fetch(column.to_s)[key.to_s]
      shape.nil? || shape.call(value)
    end
    private_class_method :fits?
  end
end
