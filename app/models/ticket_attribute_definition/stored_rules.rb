# frozen_string_literal: true

class TicketAttributeDefinition
  # How the readers take the two rule columns of a ticket field as they are stored, whatever
  # their shape. RuleShape decides what may be saved; a row saved before that check, or past
  # it, can hold anything. Each stored value is read the way the readers have always read it,
  # so a row asks of a ticket and shows on it what it did before the check existed. Where that
  # reading raised (a rule it could not take apart), the field is hidden and asks nothing.
  # Pinned by spec/models/ticket_attribute_definition_stored_rules_spec.rb.
  #
  # Two decisions on top of that reading:
  # * a visibility condition stored as null is not set (it raised before);
  # * a checkbox field asks nothing (TicketAttributeDefinition#required_for?): a box that is
  #   not ticked sends nothing, so a required one could never be "no".
  #
  # Entry point: .visible?, .required?, .strictly_required?, .requirement
  module StoredRules
    # Whether the field shows for the ticket. Each rule must hold.
    def self.visible?(rules, ticket)
      return true if rules.blank?

      pairs = visibility_pairs(rules)
      return false unless pairs

      pairs.all? { |key, value| visibility_rule_holds?(key, value, ticket) }
    end

    # Whether the ticket must have a value: the flag set (any value but null and false), and
    # the condition holding when there is one; without a condition only the flag true.
    def self.required?(rules, ticket)
      return false unless indexable?(rules)

      flag = rules['required']
      return false unless flag

      condition = rules['required_if']
      return condition_holds?(condition, ticket) if condition

      flag == true
    end

    # Required on every ticket with no condition: the flag true and no condition, or one that
    # holds nothing (an empty text or hash).
    def self.strictly_required?(rules)
      return false unless indexable?(rules)
      return false unless rules['required'] == true

      condition = rules['required_if']
      condition.blank? && (!condition || indexable?(condition))
    end

    # What the field asks of the tickets, for the field form and the list of fields:
    # * :always: every ticket (the flag true without a condition, or a condition that holds
    #   for every ticket);
    # * :conditional: the tickets a condition naming an attribute picks
    #   (TicketAttributeDefinition#required_condition);
    # * :pending: nothing yet. The field form stored a ticked box as the text "true" until
    #   2026-12, and the readers never took that text alone as a requirement. It applies once
    #   the field is saved in its form, which stores true; the form and the list say so;
    # * :none: no ticket.
    def self.requirement(rules)
      return :none unless indexable?(rules)

      flag = rules['required']
      return :none unless flag

      condition = rules['required_if']
      return condition_reach(condition) if condition
      return :always if flag == true

      flag == 'true' ? :pending : :none
    end

    # A condition is read as `the ticket's value of attribute == value`. It is a hash; one
    # stored as a text was taken apart by String#[] and keeps that reading. Anything else
    # could not be taken apart: it never holds.
    def self.condition_holds?(condition, ticket)
      return false unless indexable?(condition)

      ticket.custom_attributes[condition['attribute']] == condition['value']
    end

    # Which tickets a condition picks. Ticket values sit under texts, so a condition naming
    # no text compares the value with null for every ticket alike. A condition naming an
    # attribute picks tickets only in its saved shape (RuleShape::CONDITION); any other
    # value it compares with is one no form stores.
    def self.condition_reach(condition)
      return :none unless indexable?(condition)
      return condition['value'].nil? ? :always : :none unless condition['attribute'].is_a?(String)

      RuleShape::CONDITION.call(condition) ? :conditional : :none
    end

    def self.indexable?(value)
      value.is_a?(Hash) || value.is_a?(String)
    end

    # The rules as pairs. A list was read item by item: an item that is a list as a key and
    # its value, any other item as a key without a value. Any other column could not be read.
    def self.visibility_pairs(rules)
      case rules
      when Hash then rules.to_a
      when Array then rules.map { |rule| rule.is_a?(Array) ? rule.first(2) : [rule, nil] }
      end
    end

    def self.visibility_rule_holds?(key, value, ticket)
      case key
      when 'ticket_type' then ticket.ticket_type == value
      when 'has_attribute' then ticket.custom_attributes[value].present?
      when 'attribute_equals' then value.nil? || condition_holds?(value, ticket)
      else true
      end
    end

    private_class_method :condition_reach, :indexable?, :visibility_pairs, :visibility_rule_holds?
  end
end
