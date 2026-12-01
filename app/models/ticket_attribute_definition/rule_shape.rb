# frozen_string_literal: true

require 'bigdecimal'

class TicketAttributeDefinition
  # The shape of the two rule columns of a ticket field, `visibility_rules` and
  # `validation_rules`: what may be saved. The model validates a changed column here; the
  # readers take a stored column as it is (StoredRules), and the number inputs of a ticket and
  # the field form read its rules in this shape only (.readable).
  #
  # Each column is a hash. Of the keys the code reads:
  # * `ticket_type` and `has_attribute` are a text;
  # * `attribute_equals` and `required_if` are a condition: null (not set), or a hash with
  #   `attribute` as a text and `value` as what the attribute is compared with (`==`): null
  #   (the attribute is not set; a condition without `value` compares null too), a scalar (a
  #   text, a number, true or false), or a list of scalars (the whole value of a multiselect);
  # * `required` is true or false, or the text an earlier form stored for them
  #   (StoredRules.requirement reads that text);
  # * the number keys (`min`, `max`, `min_value`, `max_value`, `min_length`, `max_length`)
  #   are null, a number, or a text holding one (a valid floating-point number of HTML, as the
  #   form's number inputs send it: `12`, `-1.5`, `.5`, `1e3`) or nothing (an empty input);
  #   a number stays below 10**30 (NUMBER_LIMIT).
  # Keys the code does not read are left alone.
  #
  # Entry point: .valid_column?, .readable, .normalized_number, .number_text?, .number_texts_of_another_shape
  module RuleShape
    SCALAR = ->(value) { value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false }
    TEXT = ->(value) { value.is_a?(String) }
    FLAG = ->(value) { [true, false, 'true', 'false'].include?(value) }
    # A valid floating-point number of HTML, which a number input may send: optionally
    # negative, digits with or without a fraction or a fraction alone, optionally an exponent.
    NUMBER_TEXT = /\A-?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][-+]?\d+)?\z/
    # A rule's number stays below 10**NUMBER_DIGITS: no length or bound needs more, the
    # database stores no number far beyond it, and reading a text with a large exponent
    # exactly takes long. A number text is at most NUMBER_TEXT_LENGTH characters.
    NUMBER_DIGITS = 30
    NUMBER_LIMIT = 10**NUMBER_DIGITS
    NUMBER_TEXT_LENGTH = 64
    NUMBER = lambda do |value|
      value.nil? || (value.is_a?(Integer) && value.abs < NUMBER_LIMIT) ||
        (value.is_a?(Float) && value.finite? && value.abs < NUMBER_LIMIT) ||
        (value.is_a?(String) && (value.empty? || RuleShape.number_text?(value)))
    end
    COMPARED = ->(value) { value.nil? || SCALAR.call(value) || (value.is_a?(Array) && value.all?(&SCALAR)) }
    CONDITION = lambda do |value|
      next true if value.nil?
      next false unless value.is_a?(Hash)

      value = value.stringify_keys
      TEXT.call(value['attribute']) && COMPARED.call(value['value'])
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
        **NUMBER_KEYS.index_with { NUMBER }
      }.freeze
    }.freeze

    # Whether a column holds only rules of their shape.
    def self.valid_column?(column, rules)
      rules.is_a?(Hash) && rules.all? { |key, value| fits?(column, key, value) }
    end

    # The rules of a column in their saved shape: a column that is no hash is empty, and a
    # rule of another shape is left out.
    def self.readable(column, rules)
      return {} unless rules.is_a?(Hash)

      rules.select { |key, value| fits?(column, key, value) }
    end

    # Whether a text is a number a rule takes: the grammar of NUMBER_TEXT, short, and below
    # NUMBER_LIMIT. The exponent is read as digits before the text is read as a number:
    # BigDecimal reads an exponent beyond its own range as zero or infinity.
    def self.number_text?(value)
      return false unless value.length <= NUMBER_TEXT_LENGTH && value.match?(NUMBER_TEXT)
      return false if value[/[eE]([-+]?\d+)\z/, 1].to_i.abs > NUMBER_DIGITS

      BigDecimal(value).abs < NUMBER_LIMIT
    end

    # A number text as a number (a whole one as an Integer), so a rule saved from the form
    # holds the number it showed. Read exactly (BigDecimal): through a Float, a whole number
    # above 2**53 or an exponent like 1e23 would change, and a fraction a Float cannot hold
    # exactly stays the text typed. Anything else is returned as it came: an empty text stays
    # empty, and a text that is no number of a rule is left for the validation to refuse.
    def self.normalized_number(value)
      return value unless value.is_a?(String) && number_text?(value)

      number = BigDecimal(value)
      return number.to_i if number == number.truncate

      float = number.to_f
      BigDecimal(float.to_s) == number ? float : value
    end

    # The number keys of a validation column that hold a text which is no number: what a
    # number input of the field form can send and the save refuses.
    def self.number_texts_of_another_shape(rules)
      return [] unless rules.is_a?(Hash)

      NUMBER_KEYS.select { |key| rules[key].is_a?(String) && !NUMBER.call(rules[key]) }
    end

    def self.fits?(column, key, value)
      shape = SHAPES.fetch(column.to_s)[key.to_s]
      shape.nil? || shape.call(value)
    end
    private_class_method :fits?
  end
end
