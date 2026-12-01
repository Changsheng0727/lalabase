# frozen_string_literal: true

require 'rails_helper'

# The two rule columns of a ticket field have a shape. Each column is a hash; of the keys
# the code reads, ticket_type and has_attribute are a text, attribute_equals and
# required_if are null or a pair of `attribute` (a text) and `value` (null or left out, a
# single value or a list of single values), required is true or false (or the text an
# earlier form stored for them), and the number keys are null, a number, a text holding one
# (a valid floating-point number of HTML) or an empty text. Keys the code does not read are
# left alone. A rule of another shape is not saved.
#
# How a stored rule of any shape is read: spec/models/ticket_attribute_definition_stored_rules_spec.rb.
module TicketFieldRuleShapes
  CONDITION = { 'attribute' => 'kind', 'value' => 'bug' }.freeze

  SHAPES = {
    'a text' => 'x',
    'an empty text' => '',
    'a list' => ['x'],
    'an empty list' => [],
    'a hash' => { 'a' => 'x' },
    'an empty hash' => {},
    'a list of hashes' => [{ 'a' => 'x' }],
    'a number' => 1,
    'a decimal' => 1.5,
    'a number as text' => '12',
    'a negative decimal as text' => '-1.5',
    'an exponent as text' => '1e3',
    'a fraction as text' => '.5',
    'a number with a trailing dot as text' => '1.',
    'a number beyond the range of a rule as text' => '1e400',
    'a number of 40 digits as text' => '9' * 40,
    'an exponent too large to read as text' => '1e999999999999999999',
    'a number beyond the range of a rule' => 10**40,
    'true' => true,
    'false' => false,
    'nil' => nil,
    'a condition' => CONDITION,
    'a condition with a number' => { 'attribute' => 'points', 'value' => 3 },
    'a condition with false' => { 'attribute' => 'done', 'value' => false },
    'a condition comparing null' => { 'attribute' => 'kind', 'value' => nil },
    'a condition comparing a list' => { 'attribute' => 'kind', 'value' => ['bug', 3, true] },
    'a condition naming a list' => { 'attribute' => ['kind'], 'value' => 'bug' },
    'a condition comparing a hash' => { 'attribute' => 'kind', 'value' => { 'a' => 'bug' } },
    'a condition comparing a list of hashes' => { 'attribute' => 'kind', 'value' => [{ 'a' => 'bug' }] },
    'a condition comparing a list holding null' => { 'attribute' => 'kind', 'value' => ['bug', nil] },
    'a condition without a value' => { 'attribute' => 'kind' }
  }.freeze

  CONDITION_SHAPES = ['nil', 'a condition', 'a condition with a number', 'a condition with false',
                      'a condition comparing null', 'a condition comparing a list',
                      'a condition without a value'].freeze
  TEXT_SHAPES = ['a text', 'an empty text', 'a number as text', 'a negative decimal as text', 'an exponent as text',
                 'a fraction as text', 'a number with a trailing dot as text', 'a number beyond the range of a rule as text',
                 'a number of 40 digits as text', 'an exponent too large to read as text'].freeze
  NUMBER_SHAPES = ['nil', 'a number', 'a decimal', 'a number as text', 'a negative decimal as text',
                   'an exponent as text', 'a fraction as text', 'an empty text'].freeze

  # Column, key, and the shapes that are saved. Every other shape of SHAPES is refused.
  KEYS = [
    ['visibility_rules', 'ticket_type', TEXT_SHAPES],
    ['visibility_rules', 'has_attribute', TEXT_SHAPES],
    ['visibility_rules', 'attribute_equals', CONDITION_SHAPES],
    ['validation_rules', 'required', %w[true false]],
    ['validation_rules', 'required_if', CONDITION_SHAPES],
    *%w[min max min_value max_value min_length max_length].map { |key| ['validation_rules', key, NUMBER_SHAPES] },
    ['visibility_rules', 'an_older_key', SHAPES.keys],
    ['validation_rules', 'an_older_key', SHAPES.keys]
  ].freeze

  # A whole column that is no hash. A text given to a jsonb column is read as JSON, so the
  # text is written as JSON.
  HOLDING_SOMETHING = { 'a text' => '"x"', 'a list' => ['x'], 'a list of hashes' => [{ 'a' => 'x' }], 'a number' => 1,
                        'true' => true }.freeze
  HOLDING_NOTHING = { 'null' => nil, 'an empty list' => [], 'false' => false }.freeze

  # What the rest of the column holds, so a rule that counts as not set changes an answer.
  BASES = {
    'required' => { 'required_if' => CONDITION },
    'required_if' => { 'required' => true }
  }.freeze
end

RSpec.describe TicketAttributeDefinition, 'rule shapes' do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def other_column(column)
    (%w[visibility_rules validation_rules] - [column]).first
  end

  describe 'saving' do
    TicketFieldRuleShapes::KEYS.each do |column, key, saved|
      TicketFieldRuleShapes::SHAPES.each do |shape_name, shape|
        if saved.include?(shape_name)
          it "saves #{key} as #{shape_name} in #{column}" do
            definition = build(:ticket_attribute_definition, project: project, column => { key => shape })

            expect(definition).to be_valid
          end
        else
          it "refuses #{key} as #{shape_name} in #{column}, on that column" do
            definition = build(:ticket_attribute_definition, project: project, column => { key => shape })

            expect(definition).not_to be_valid
            expect(definition.errors.details[other_column(column).to_sym]).to be_empty
            if TicketAttributeDefinition::RuleShape::NUMBER_KEYS.include?(key) && shape.is_a?(String)
              # What a number input of the form can send: the message names the input.
              expect(definition.errors.details[column.to_sym]).to be_empty
              expect(definition.errors.details[:base].pluck(:error, :value)).to eq([[:rule_not_a_number, shape]])
            else
              expect(definition.errors.details[column.to_sym]).to eq([{ error: :invalid_shape }])
            end
          end
        end
      end
    end

    it 'saves required as true or false, and as the texts an earlier form stored for them' do
      ['true', 'false', true, false].each do |flag|
        expect(build(:ticket_attribute_definition, project: project, validation_rules: { 'required' => flag })).to be_valid
      end
    end

    it 'saves what the form of a field sends' do
      rules = { 'required' => 'true', 'min_length' => '2', 'max_length' => '' }

      expect(build(:ticket_attribute_definition, project: project, validation_rules: rules)).to be_valid
    end

    %w[visibility_rules validation_rules].each do |column|
      { 'a list' => ['x'], 'a list of hashes' => [{ 'a' => 'x' }], 'a number' => 1, 'true' => true }.each do |shape_name, shape|
        it "refuses #{column} as #{shape_name}" do
          definition = build(:ticket_attribute_definition, project: project, column => shape)

          expect(definition).not_to be_valid
          expect(definition.errors.details[column.to_sym]).to eq([{ error: :invalid_shape }])
        end
      end
    end

    it 'adds one error per column, whatever the number of rules of another shape' do
      definition = build(:ticket_attribute_definition, project: project,
                                                       visibility_rules: { 'ticket_type' => ['a'], 'has_attribute' => 1 },
                                                       validation_rules: { 'required' => 'x', 'min' => [1] })

      expect(definition).not_to be_valid
      expect(definition.errors.details.slice(:visibility_rules, :validation_rules))
        .to eq(visibility_rules: [{ error: :invalid_shape }], validation_rules: [{ error: :invalid_shape }])
    end

    it 'saves a row whose rules are of another shape when the rules are not changed' do
      definition = create(:ticket_attribute_definition, project: project)
      definition.update_columns(visibility_rules: { 'attribute_equals' => ['x'] }, validation_rules: ['x'])

      expect(definition.reload.update(position: 3)).to be(true)
      expect(definition.reload.position).to eq(3)
    end

    it 'names the columns in both languages' do
      definition = build(:ticket_attribute_definition, project: project, visibility_rules: ['x'], validation_rules: ['x'])
      definition.valid?

      %i[de en].each do |locale|
        I18n.with_locale(locale) do
          messages = definition.errors.full_messages
          %i[visibility_rules validation_rules].each do |column|
            text = I18n.t("activerecord.errors.models.ticket_attribute_definition.attributes.#{column}.invalid_shape",
                          raise: true)
            expect(messages).to include("#{TicketAttributeDefinition.human_attribute_name(column)} #{text}")
          end
        end
      end
    end
  end

  # The field form stored a ticked box as the text "true" until 2026-12 (StoredRules.requirement,
  # :pending).
  describe 'the required flag' do
    def stored(rules)
      definition = create(:ticket_attribute_definition, project: project)
      definition.update_columns(validation_rules: rules)
      definition.reload
    end

    # Only the field form puts the flag into effect, with the save it announces. Another
    # writer that changes the rules leaves the text as it is.
    it 'keeps the text "true" as it is on a save, with or without a change of the rules' do
      definition = stored('required' => 'true', 'min' => ['x'])

      expect(definition.update(position: 3)).to be(true)
      expect(definition.reload.validation_rules).to eq('required' => 'true', 'min' => ['x'])

      expect(definition.update(validation_rules: { 'required' => 'true', 'min_length' => '2' })).to be(true)
      expect(definition.reload.validation_rules).to eq('required' => 'true', 'min_length' => '2')
      expect(definition.requirement).to eq(:pending)
    end
  end

  describe 'reading the rules once' do
    let(:ticket) { double('ticket', ticket_type: 'bug', custom_attributes: { 'kind' => 'bug' }) }

    it 'filters the validation rules once for many number inputs' do
      definition = create(:ticket_attribute_definition, project: project, validation_rules: { 'min' => '1', 'max' => '9' })
      allow(TicketAttributeDefinition::RuleShape).to receive(:readable).and_call_original

      3.times { definition.readable_validation_rules.values_at('min', 'max') }

      expect(TicketAttributeDefinition::RuleShape).to have_received(:readable).with(:validation_rules, anything).once
    end

    it 'reads the rules again once they change, in place, by assignment or in the database' do
      definition = create(:ticket_attribute_definition, project: project, validation_rules: { 'min' => '1' })
      expect(definition.readable_validation_rules).to eq('min' => '1')

      definition.validation_rules['min'] = '2'
      expect(definition.readable_validation_rules).to eq('min' => '2')

      definition.validation_rules = { 'min' => '3', 'max' => ['x'] }
      expect(definition.readable_validation_rules).to eq('min' => '3')

      definition.update_columns(validation_rules: { 'max' => '9' })
      expect(definition.reload.readable_validation_rules).to eq('max' => '9')
    end
  end
end
