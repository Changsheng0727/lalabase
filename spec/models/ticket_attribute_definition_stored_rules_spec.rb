# frozen_string_literal: true

require 'rails_helper'

# The readers take the two rule columns of a ticket field as they are stored, whatever their
# shape (TicketAttributeDefinition::StoredRules): a row asks of a ticket and shows on it what
# it did before its rules had a checked shape, until the field is saved in its form. The
# tables hold those answers for three tickets, taken from the readers as they were. Where
# those readers raised (marked), the field is hidden and asks nothing. Two decisions differ on
# purpose: a visibility condition stored as null is not set, and a checkbox field is never
# required.
module TicketFieldStoredRules
  # [ticket_type, custom_attributes]
  TICKETS = [['bug', { 'kind' => 'x' }], ['feature', {}], [nil, { 'kind' => %w[a b] }]].freeze

  # [visibility_rules as stored, visible_for? for each ticket]
  VISIBILITY = [
    [nil, [true, true, true]],
    [{}, [true, true, true]],
    [[], [true, true, true]],
    [['x'], [true, true, true]],
    [[%w[ticket_type bug]], [true, false, false]],
    [['attribute_equals'], [true, true, true]], # raised before; an item without a value is a condition stored as null
    ['x', [false, false, false]], # raised before
    [5, [false, false, false]], # raised before
    [true, [false, false, false]], # raised before
    ['', [true, true, true]],
    [{ 'ticket_type' => 'bug' }, [true, false, false]],
    [{ 'ticket_type' => ['bug'] }, [false, false, false]],
    [{ 'ticket_type' => nil }, [false, false, true]],
    [{ 'ticket_type' => 5 }, [false, false, false]],
    [{ 'has_attribute' => 'kind' }, [true, false, true]],
    [{ 'has_attribute' => ['kind'] }, [false, false, false]],
    [{ 'has_attribute' => nil }, [false, false, false]],
    [{ 'attribute_equals' => { 'attribute' => 'kind', 'value' => 'x' } }, [true, false, false]],
    [{ 'attribute_equals' => { 'attribute' => 'kind', 'value' => %w[a b] } }, [false, false, true]],
    [{ 'attribute_equals' => { 'attribute' => 'kind' } }, [false, true, false]],
    [{ 'attribute_equals' => {} }, [true, true, true]],
    [{ 'attribute_equals' => { 'attribute' => ['a'], 'value' => nil } }, [true, true, true]],
    [{ 'attribute_equals' => { 'attribute' => ['a'] } }, [true, true, true]],
    [{ 'attribute_equals' => { 'attribute' => ['a'], 'value' => 'x' } }, [false, false, false]],
    [{ 'attribute_equals' => { 'attribute' => nil, 'value' => nil } }, [true, true, true]],
    [{ 'attribute_equals' => { 'attribute' => { 'k' => 1 } } }, [true, true, true]],
    [{ 'attribute_equals' => { 'value' => 'x' } }, [false, false, false]],
    [{ 'attribute_equals' => { 'attribute' => 'kind', 'value' => { 'a' => 1 } } }, [false, false, false]],
    [{ 'attribute_equals' => 'x' }, [true, true, true]],
    [{ 'attribute_equals' => nil }, [true, true, true]], # raised before; a condition stored as null is not set
    [{ 'attribute_equals' => [] }, [false, false, false]], # raised before
    [{ 'attribute_equals' => 5 }, [false, false, false]], # raised before
    [{ 'unknown' => 1 }, [true, true, true]],
    [{ 'ticket_type' => 'bug', 'attribute_equals' => {} }, [true, false, false]]
  ].freeze

  # [validation_rules as stored, required_for? for each ticket, strictly_required?]
  VALIDATION = [
    [{ 'required' => true }, [true, true, true, true]],
    [{ 'required' => true, 'required_if' => nil }, [true, true, true, true]],
    [{ 'required' => true, 'required_if' => false }, [true, true, true, true]],
    [{ 'required' => true, 'required_if' => '' }, [true, true, true, true]],
    [{ 'required' => true, 'required_if' => {} }, [true, true, true, true]],
    [{ 'required' => true, 'required_if' => [] }, [false, false, false, false]], # raised before
    [{ 'required' => true, 'required_if' => 'x' }, [true, true, true, false]],
    [{ 'required' => true, 'required_if' => { 'attribute' => 'kind', 'value' => 'x' } }, [true, false, false, false]],
    [{ 'required' => true, 'required_if' => { 'attribute' => 'kind' } }, [false, true, false, false]],
    [{ 'required' => true, 'required_if' => { 'attribute' => ['k'] } }, [true, true, true, false]],
    [{ 'required' => true, 'required_if' => { 'attribute' => ['k'], 'value' => 'x' } }, [false, false, false, false]],
    [{ 'required' => true, 'required_if' => { 'attribute' => 'kind', 'value' => { 'a' => 1 } } }, [false, false, false, false]],
    [{ 'required' => true, 'required_if' => true }, [false, false, false, false]], # raised before
    [{ 'required' => 'true' }, [false, false, false, false]],
    [{ 'required' => 'true', 'required_if' => nil }, [false, false, false, false]],
    [{ 'required' => 'true', 'required_if' => false }, [false, false, false, false]],
    [{ 'required' => 'true', 'required_if' => '' }, [true, true, true, false]],
    [{ 'required' => 'true', 'required_if' => {} }, [true, true, true, false]],
    [{ 'required' => 'true', 'required_if' => [] }, [false, false, false, false]], # raised before
    [{ 'required' => 'true', 'required_if' => 'x' }, [true, true, true, false]],
    [{ 'required' => 'true', 'required_if' => { 'attribute' => 'kind', 'value' => 'x' } }, [true, false, false, false]],
    [{ 'required' => 'true', 'required_if' => { 'attribute' => 'kind' } }, [false, true, false, false]],
    [{ 'required' => 'true', 'required_if' => { 'attribute' => ['k'] } }, [true, true, true, false]],
    [{ 'required' => 'true', 'required_if' => { 'attribute' => ['k'], 'value' => 'x' } }, [false, false, false, false]],
    [{ 'required' => 'true', 'required_if' => { 'attribute' => 'kind', 'value' => { 'a' => 1 } } }, [false, false, false, false]],
    [{ 'required' => 'true', 'required_if' => true }, [false, false, false, false]], # raised before
    [{ 'required' => 'false' }, [false, false, false, false]],
    [{ 'required' => 'false', 'required_if' => nil }, [false, false, false, false]],
    [{ 'required' => 'false', 'required_if' => false }, [false, false, false, false]],
    [{ 'required' => 'false', 'required_if' => '' }, [true, true, true, false]],
    [{ 'required' => 'false', 'required_if' => {} }, [true, true, true, false]],
    [{ 'required' => 'false', 'required_if' => [] }, [false, false, false, false]], # raised before
    [{ 'required' => 'false', 'required_if' => 'x' }, [true, true, true, false]],
    [{ 'required' => 'false', 'required_if' => { 'attribute' => 'kind', 'value' => 'x' } }, [true, false, false, false]],
    [{ 'required' => 'false', 'required_if' => { 'attribute' => 'kind' } }, [false, true, false, false]],
    [{ 'required' => 'false', 'required_if' => { 'attribute' => ['k'] } }, [true, true, true, false]],
    [{ 'required' => 'false', 'required_if' => { 'attribute' => ['k'], 'value' => 'x' } }, [false, false, false, false]],
    [{ 'required' => 'false', 'required_if' => { 'attribute' => 'kind', 'value' => { 'a' => 1 } } }, [false, false, false, false]],
    [{ 'required' => 'false', 'required_if' => true }, [false, false, false, false]], # raised before
    [nil, [false, false, false, false]], # raised before
    [[], [false, false, false, false]], # raised before
    ['x', [false, false, false, false]],
    [['required', true], [false, false, false, false]], # raised before
    [{}, [false, false, false, false]]
  ].freeze
end

RSpec.describe TicketAttributeDefinition, 'stored rules', :ci_guard do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:tickets) do
    TicketFieldStoredRules::TICKETS.map do |type, values|
      double('ticket', ticket_type: type, custom_attributes: values)
    end
  end

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  # The rules written past the validation, read back from the database.
  def stored(column, rules, field_type: 'text')
    definition = create(:ticket_attribute_definition, project: project, field_type: field_type)
    definition.update_columns(column => rules)
    definition.reload
  end

  describe 'visibility' do
    TicketFieldStoredRules::VISIBILITY.each do |rules, answers|
      it "reads visibility_rules stored as #{rules.inspect} as before" do
        definition = stored(:visibility_rules, rules)

        expect(tickets.map { |ticket| definition.visible_for?(ticket) }).to eq(answers)
      end
    end
  end

  describe 'requirement' do
    TicketFieldStoredRules::VALIDATION.each do |rules, answers|
      it "reads validation_rules stored as #{rules.inspect} as before" do
        definition = stored(:validation_rules, rules)

        expect(tickets.map { |ticket| definition.required_for?(ticket) } + [definition.strictly_required?]).to eq(answers)
      end

      # The form's box and the list's badge say what the tickets get.
      it "names what validation_rules stored as #{rules.inspect} ask" do
        definition = stored(:validation_rules, rules)
        required = tickets.map { |ticket| definition.required_for?(ticket) }

        case definition.requirement
        when :always then expect(required).to all(be(true))
        when :none, :pending then expect(required).to all(be(false))
        else expect(definition.requirement).to eq(:conditional)
        end
      end
    end

    {
      { 'required' => true } => :always,
      { 'required' => 'true' } => :pending,
      { 'required' => true, 'required_if' => false } => :always,
      { 'required' => true, 'required_if' => {} } => :always,
      { 'required' => 'true', 'required_if' => {} } => :always,
      { 'required' => 'true', 'required_if' => { 'attribute' => ['k'] } } => :always,
      { 'required' => true, 'required_if' => { 'attribute' => 'kind', 'value' => 'x' } } => :conditional,
      { 'required' => 'false', 'required_if' => { 'attribute' => 'kind', 'value' => 'x' } } => :conditional,
      { 'required' => true, 'required_if' => { 'attribute' => ['k'], 'value' => 'x' } } => :none,
      { 'required' => true, 'required_if' => { 'attribute' => 'kind', 'value' => { 'a' => 1 } } } => :none,
      { 'required' => true, 'required_if' => [] } => :none,
      { 'required' => 'false' } => :none,
      { 'required' => false } => :none
    }.each do |rules, requirement|
      it "names validation_rules stored as #{rules.inspect} #{requirement}" do
        definition = stored(:validation_rules, rules)

        expect(definition.requirement).to eq(requirement)
        expect(definition.required_flag?).to be(requirement != :none)
        expect(definition.required_pending?).to be(requirement == :pending)
        expect(definition.required_condition).to eq(requirement == :conditional ? rules['required_if'] : nil)
      end
    end
  end

  # The field form shows a stored condition and keeps it, so a ticked box asks what it shows.
  it 'names a stored condition whatever the flag, but not for a checkbox field' do
    condition = { 'attribute' => 'kind', 'value' => 'x' }
    unticked = stored(:validation_rules, { 'required' => false, 'required_if' => condition })
    checkbox = stored(:validation_rules, { 'required' => true, 'required_if' => condition }, field_type: 'checkbox')

    expect([unticked.requirement, unticked.required_condition]).to eq([:none, condition])
    expect(checkbox.required_condition).to be_nil
  end

  describe 'a checkbox field' do
    [{ 'required' => true }, { 'required' => true, 'required_if' => {} }, { 'required' => 'true' },
     { 'required' => true, 'required_if' => { 'attribute' => 'kind', 'value' => 'x' } }].each do |rules|
      it "asks nothing with validation_rules stored as #{rules.inspect}" do
        select = stored(:validation_rules, rules)
        checkbox = stored(:validation_rules, rules, field_type: 'checkbox')

        expect(select.requirement).not_to eq(:none)
        expect(tickets.map { |ticket| checkbox.required_for?(ticket) }).to all(be(false))
        expect([checkbox.strictly_required?, checkbox.requirement, checkbox.required_flag?]).to eq([false, :none, false])
      end
    end
  end
end
