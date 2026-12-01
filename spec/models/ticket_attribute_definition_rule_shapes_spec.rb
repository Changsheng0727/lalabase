# frozen_string_literal: true

require 'rails_helper'

# The two rule columns of a ticket field have a shape. Each column is a hash; of the keys
# the code reads, ticket_type and has_attribute are a text, attribute_equals and
# required_if are a pair of `attribute` (a text) and `value` (null, a single value or a
# list of single values), required is true or false (or the text the form sends for them,
# stored as true or false), and the number keys are a single value. Keys the code does
# not read are left alone.
#
# A rule of another shape is not saved, and one stored anyway counts as not set:
# visible_for?, required_for? and strictly_required? answer as for a row without it.
# One exception: a required_if that is stored (anything but null) in another shape, an
# empty one included, is a condition that cannot hold, so the field is not required. Read
# as not set, it would make the field required for every ticket.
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

  CONDITION_SHAPES = ['a condition', 'a condition with a number', 'a condition with false',
                      'a condition comparing null', 'a condition comparing a list'].freeze
  TEXT_SHAPES = ['a text', 'an empty text'].freeze
  SCALAR_SHAPES = [*TEXT_SHAPES, 'a number', 'true', 'false'].freeze

  # Column, key, and the shapes that are saved. Every other shape of SHAPES is refused.
  KEYS = [
    ['visibility_rules', 'ticket_type', TEXT_SHAPES],
    ['visibility_rules', 'has_attribute', TEXT_SHAPES],
    ['visibility_rules', 'attribute_equals', CONDITION_SHAPES],
    ['validation_rules', 'required', %w[true false]],
    ['validation_rules', 'required_if', CONDITION_SHAPES],
    *%w[min max min_value max_value min_length max_length].map { |key| ['validation_rules', key, SCALAR_SHAPES] },
    ['visibility_rules', 'an_older_key', SHAPES.keys],
    ['validation_rules', 'an_older_key', SHAPES.keys]
  ].freeze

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
            expect(definition.errors.details[column.to_sym]).to eq([{ error: :invalid_shape }])
            expect(definition.errors.details[other_column(column).to_sym]).to be_empty
          end
        end
      end
    end

    it 'saves required as the texts the form sends, and as false' do
      %w[true false].push(false).each do |flag|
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

  describe 'reading a rule stored in another shape' do
    let(:ticket) do
      double('ticket', ticket_type: 'bug',
                       custom_attributes: { 'kind' => 'bug', 'x' => 'set', 'points' => 3, 'done' => false,
                                            'tags' => %w[urgent later] })
    end

    def answers_of(definition)
      [definition.visible_for?(ticket), definition.required_for?(ticket), definition.strictly_required?]
    end

    # The rules written past the validation, read back from the database.
    def answers(column, rules)
      definition = create(:ticket_attribute_definition, project: project)
      definition.update_columns(column => rules)
      answers_of(definition.reload)
    end

    # The same field with rules of the right shape only, never stored.
    def answers_without(column, rules)
      answers_of(build(:ticket_attribute_definition, project: project, column => rules))
    end

    TicketFieldRuleShapes::KEYS.each do |column, key, saved|
      next if key == 'an_older_key'

      TicketFieldRuleShapes::SHAPES.each do |shape_name, shape|
        next if saved.include?(shape_name)
        next if key == 'required_if' && !shape.nil?

        it "reads #{key} as #{shape_name} in #{column} as not set" do
          base = column == 'validation_rules' ? TicketFieldRuleShapes::BASES.fetch(key, { 'required' => true }) : { 'ticket_type' => 'bug' }

          expect(answers(column, base.merge(key => shape))).to eq(answers_without(column, base))
        end
      end
    end

    TicketFieldRuleShapes::SHAPES.each do |shape_name, shape|
      next if shape.nil? || TicketFieldRuleShapes::CONDITION_SHAPES.include?(shape_name)

      it "reads required_if as #{shape_name} as a condition that does not hold" do
        expect(answers('validation_rules', { 'required' => true, 'required_if' => shape })).to eq([true, false, false])
      end
    end

    %w[visibility_rules validation_rules].each do |column|
      # A text given to a jsonb column is read as JSON, so the text is written as JSON.
      { 'a text' => '"x"', 'a list' => ['x'], 'a list of hashes' => [{ 'a' => 'x' }], 'a number' => 1, 'true' => true,
        'null' => nil }.each do |shape_name, shape|
        it "reads #{column} stored as #{shape_name} as empty" do
          expect(answers(column, shape)).to eq(answers_without(column, {}))
        end
      end
    end

    it 'still reads the rules of the right shape' do
      expect(answers('visibility_rules', { 'attribute_equals' => { 'attribute' => 'kind', 'value' => 'task' } }).first).to be(false)
      expect(answers('validation_rules', { 'required' => true, 'required_if' => { 'attribute' => 'done', 'value' => false } }))
        .to eq([true, true, false])
    end

    it 'reads a condition comparing null as "the attribute is not set"' do
      expect(answers('visibility_rules', { 'attribute_equals' => { 'attribute' => 'customer', 'value' => nil } }).first).to be(true)
      expect(answers('visibility_rules', { 'attribute_equals' => { 'attribute' => 'kind', 'value' => nil } }).first).to be(false)
      expect(answers('validation_rules', { 'required' => true, 'required_if' => { 'attribute' => 'customer', 'value' => nil } }))
        .to eq([true, true, false])
    end

    it 'reads a condition comparing a list as the whole value of a multiselect' do
      expect(answers('validation_rules', { 'required' => true, 'required_if' => { 'attribute' => 'tags', 'value' => %w[urgent later] } }))
        .to eq([true, true, false])
      expect(answers('validation_rules', { 'required' => true, 'required_if' => { 'attribute' => 'tags', 'value' => ['urgent'] } }))
        .to eq([true, false, false])
      expect(answers('visibility_rules', { 'attribute_equals' => { 'attribute' => 'tags', 'value' => %w[urgent later] } }).first)
        .to be(true)
    end
  end

  # The field form's checkbox posts the text "true", a hidden field before it "false". Both
  # are stored as true and false; a row stored before that still holds the text, and the
  # readers take the text as the flag it names, with or without a condition.
  describe 'the required flag' do
    let(:ticket) { double('ticket', ticket_type: 'bug', custom_attributes: { 'kind' => 'bug' }) }
    let(:condition) { { 'attribute' => 'kind', 'value' => 'bug' } }

    def stored(rules)
      definition = create(:ticket_attribute_definition, project: project)
      definition.update_columns(validation_rules: rules)
      definition.reload
    end

    it 'reads the text "true" as set, with and without a condition' do
      expect(stored('required' => 'true')).to have_attributes(required_flag?: true, strictly_required?: true)
      expect(stored('required' => 'true').required_for?(ticket)).to be(true)
      expect(stored('required' => 'true', 'required_if' => condition).required_for?(ticket)).to be(true)
    end

    it 'reads the text "false" as not set, with and without a condition' do
      expect(stored('required' => 'false')).to have_attributes(required_flag?: false, strictly_required?: false)
      expect(stored('required' => 'false').required_for?(ticket)).to be(false)
      expect(stored('required' => 'false', 'required_if' => condition).required_for?(ticket)).to be(false)
      expect(stored('required' => false, 'required_if' => condition).required_for?(ticket)).to be(false)
    end

    { 'true' => true, 'false' => false }.each do |text, flag|
      it "stores the text \"#{text}\" the form sends as #{flag}" do
        definition = create(:ticket_attribute_definition, project: project,
                                                          validation_rules: { 'required' => text, 'min_length' => '2' })

        expect(definition.reload.validation_rules).to eq('required' => flag, 'min_length' => '2')
      end
    end

    it 'leaves a stored text alone on a save that does not change the rules' do
      definition = stored('required' => 'true', 'min' => ['x'])

      expect(definition.update(position: 3)).to be(true)
      expect(definition.reload.validation_rules).to eq('required' => 'true', 'min' => ['x'])
    end
  end

  describe 'reading the rules once' do
    let(:ticket) { double('ticket', ticket_type: 'bug', custom_attributes: { 'kind' => 'bug' }) }

    it 'filters each column once for many questions' do
      definition = create(:ticket_attribute_definition, project: project, visibility_rules: { 'ticket_type' => 'bug' },
                                                        validation_rules: { 'required' => true })
      allow(TicketAttributeDefinition::RuleShape).to receive(:readable).and_call_original

      3.times { [definition.visible_for?(ticket), definition.required_for?(ticket), definition.strictly_required?] }

      expect(TicketAttributeDefinition::RuleShape).to have_received(:readable).with(:visibility_rules, anything).once
      expect(TicketAttributeDefinition::RuleShape).to have_received(:readable).with(:validation_rules, anything).once
    end

    it 'reads the rules again once they change, in place, by assignment or in the database' do
      definition = create(:ticket_attribute_definition, project: project, validation_rules: { 'required' => true })
      expect(definition.strictly_required?).to be(true)

      definition.validation_rules['required'] = false
      expect(definition.strictly_required?).to be(false)

      definition.validation_rules = { 'required' => true, 'required_if' => { 'attribute' => 'kind', 'value' => 'bug' } }
      expect(definition.strictly_required?).to be(false)

      definition.validation_rules['required_if']['value'] = 'task'
      expect(definition.required_for?(ticket)).to be(false)

      definition.update_columns(validation_rules: { 'required' => true })
      expect(definition.reload.strictly_required?).to be(true)
    end
  end
end
