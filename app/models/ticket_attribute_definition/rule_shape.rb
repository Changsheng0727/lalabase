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
  #   is not set; a condition without `value` compares null too), a scalar (a text, a
  #   number, true or false), or a list of scalars (the whole value of a multiselect);
  # * `required` is true or false, or the text an earlier form of a field stored for them
  #   (TicketAttributeDefinition#requirement reads that text);
  # * the number keys (`min`, `max`, `min_value`, `max_value`, `min_length`, `max_length`)
  #   are a number, or a text holding one or nothing: the form sends its number inputs as
  #   texts, an empty input as an empty text.
  # Keys the code does not read are left alone: no reader looks at them.
  #
  # A rule of another shape is not saved. Stored anyway, it never makes a field apply to
  # more tickets than without it: a visibility rule of another shape (or a visibility
  # column that holds something but no hash) is a condition that cannot hold, and so is a
  # `required_if` of another shape (anything but null). Any other rule of another shape
  # counts as not set.
  #
  # Entry point: .valid_column?, .whole?, .readable, .flag_set?
  module RuleShape
    SCALAR = ->(value) { value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false }
    TEXT = ->(value) { value.is_a?(String) }
    FLAG = ->(value) { [true, false, 'true', 'false'].include?(value) }
    # A whole or decimal number as the form's number inputs send it, optionally negative.
    NUMBER_TEXT = /\A-?\d+(?:\.\d+)?\z/
    NUMBER = lambda do |value|
      value.is_a?(Integer) || (value.is_a?(Float) && value.finite?) ||
        (value.is_a?(String) && (value.empty? || value.match?(NUMBER_TEXT)))
    end
    COMPARED = ->(value) { value.nil? || SCALAR.call(value) || (value.is_a?(Array) && value.all?(&SCALAR)) }
    CONDITION = lambda do |value|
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

    # Whether a column holds no rule of another shape: nothing at all (null, or an empty
    # value of any kind), or a hash of rules of their shape.
    def self.whole?(column, rules)
      rules.blank? || valid_column?(column, rules)
    end

    # The rules of a column as the readers take them: a column that is no hash is empty,
    # and a rule of another shape is left out.
    def self.readable(column, rules)
      return {} unless rules.is_a?(Hash)

      rules.select { |key, value| fits?(column, key, value) }
    end

    # Whether a `required` flag of its shape is ticked: true, or the text for it.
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
