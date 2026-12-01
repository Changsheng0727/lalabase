# frozen_string_literal: true

require 'rails_helper'

# The two rule columns of a ticket field have a shape. Each column is a hash; of the keys
# the code reads, ticket_type and has_attribute are a text, attribute_equals and
# required_if are a pair of `attribute` (a text) and `value` (null or left out, a single
# value or a list of single values), required is true or false (or the text an earlier
# form stored for them), and the number keys are a number, a text holding one or an empty
# text. Keys the code does not read are left alone.
#
# A rule of another shape is not saved. Stored anyway, it never makes a field apply to more
# tickets: a visibility rule of another shape, and a visibility column that holds something
# but no hash, hide the field; a required_if stored (anything but null) in another shape,
# an empty one included, is a condition that cannot hold, so the field is not required.
# Every other rule of another shape counts as not set: visible_for?, required_for? and
# strictly_required? answer as for a row without it.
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
                      'a condition comparing null', 'a condition comparing a list',
                      'a condition without a value'].freeze
  TEXT_SHAPES = ['a text', 'an empty text', 'a number as text', 'a negative decimal as text'].freeze
  NUMBER_SHAPES = ['a number', 'a decimal', 'a number as text', 'a negative decimal as text', 'an empty text'].freeze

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
            expect(definition.errors.details[column.to_sym]).to eq([{ error: :invalid_shape }])
            expect(definition.errors.details[other_column(column).to_sym]).to be_empty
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

        if column == 'visibility_rules'
          # Read as not set, the rule would show the field (and then require it) on tickets
          # its rules leave out.
          it "reads #{key} as #{shape_name} in #{column} as a condition that does not hold" do
            base = { 'ticket_type' => 'bug' }

            expect(answers_without(column, base).first).to be(true)
            expect(answers(column, base.merge(key => shape))).to eq([false, false, false])
          end
        elsif key != 'required_if' || shape.nil?
          it "reads #{key} as #{shape_name} in #{column} as not set" do
            base = TicketFieldRuleShapes::BASES.fetch(key, { 'required' => true })

            expect(answers(column, base.merge(key => shape))).to eq(answers_without(column, base))
          end
        end
      end
    end

    it 'hides a required field whose visibility rule is of another shape, for a ticket of every type' do
      definition = create(:ticket_attribute_definition, project: project)
      definition.update_columns(visibility_rules: { 'ticket_type' => ['bug'] }, validation_rules: { 'required' => true })
      definition.reload

      %w[bug task].each do |type|
        expect(definition.visible_for?(double('ticket', ticket_type: type, custom_attributes: {}))).to be(false)
      end
    end

    TicketFieldRuleShapes::SHAPES.each do |shape_name, shape|
      next if shape.nil? || TicketFieldRuleShapes::CONDITION_SHAPES.include?(shape_name)

      it "reads required_if as #{shape_name} as a condition that does not hold" do
        expect(answers('validation_rules', { 'required' => true, 'required_if' => shape })).to eq([true, false, false])
      end
    end

    TicketFieldRuleShapes::HOLDING_SOMETHING.merge(TicketFieldRuleShapes::HOLDING_NOTHING).each do |shape_name, shape|
      it "reads validation_rules stored as #{shape_name} as empty" do
        expect(answers('validation_rules', shape)).to eq(answers_without('validation_rules', {}))
      end
    end

    TicketFieldRuleShapes::HOLDING_SOMETHING.each do |shape_name, shape|
      it "reads visibility_rules stored as #{shape_name} as a condition that does not hold" do
        expect(answers('visibility_rules', shape)).to eq([false, false, false])
      end
    end

    TicketFieldRuleShapes::HOLDING_NOTHING.each do |shape_name, shape|
      it "reads visibility_rules stored as #{shape_name} as empty" do
        expect(answers('visibility_rules', shape)).to eq(answers_without('visibility_rules', {}))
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

    # Before the shape existed, the readers compared condition['value'], which is nil.
    it 'reads a condition without a value as one comparing null' do
      expect(answers('visibility_rules', { 'attribute_equals' => { 'attribute' => 'customer' } }).first).to be(true)
      expect(answers('visibility_rules', { 'attribute_equals' => { 'attribute' => 'kind' } }).first).to be(false)
      expect(answers('validation_rules', { 'required' => true, 'required_if' => { 'attribute' => 'customer' } }))
        .to eq([true, true, false])
      expect(answers('validation_rules', { 'required' => true, 'required_if' => { 'attribute' => 'kind' } }))
        .to eq([true, false, false])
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

  # The field form stored a ticked box as the text "true" until 2026-12, and the readers
  # never took that text as a requirement for every ticket. It stays without effect until the
  # field is saved in its form (:pending); the form and the list say so. The box and the
  # badge (#required_flag?) follow what the tickets get, or will once the field is saved.
  describe 'the required flag' do
    let(:ticket) { double('ticket', ticket_type: 'bug', custom_attributes: { 'kind' => 'bug' }) }
    let(:other_ticket) { double('ticket', ticket_type: 'bug', custom_attributes: { 'kind' => 'task' }) }
    let(:condition) { { 'attribute' => 'kind', 'value' => 'bug' } }

    def stored(rules)
      definition = create(:ticket_attribute_definition, project: project)
      definition.update_columns(validation_rules: rules)
      definition.reload
    end

    def reading(definition)
      [definition.requirement, definition.required_flag?, definition.required_pending?, definition.strictly_required?,
       definition.required_for?(ticket), definition.required_for?(other_ticket)]
    end

    {
      'true alone' => [{ 'required' => true }, [:always, true, false, true, true, true]],
      'the text "true" alone' => [{ 'required' => 'true' }, [:pending, true, true, false, false, false]],
      'true with a condition' => [{ 'required' => true, 'required_if' => :condition }, [:conditional, true, false, false, true, false]],
      'the text "true" with a condition' => [{ 'required' => 'true', 'required_if' => :condition },
                                             [:conditional, true, false, false, true, false]],
      'true with a condition of another shape' => [{ 'required' => true, 'required_if' => ['x'] },
                                                   [:none, false, false, false, false, false]],
      'the text "true" with a condition of another shape' => [{ 'required' => 'true', 'required_if' => {} },
                                                              [:none, false, false, false, false, false]],
      'false' => [{ 'required' => false }, [:none, false, false, false, false, false]],
      'the text "false"' => [{ 'required' => 'false' }, [:none, false, false, false, false, false]],
      'the text "false" with a condition' => [{ 'required' => 'false', 'required_if' => :condition },
                                              [:none, false, false, false, false, false]],
      'a flag of another shape' => [{ 'required' => 'yes' }, [:none, false, false, false, false, false]]
    }.each do |name, (rules, expected)|
      it "reads #{name}" do
        rules = rules.transform_values { |value| value == :condition ? condition : value }

        expect(reading(stored(rules))).to eq(expected)
      end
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

    it 'filters each column once for many questions' do
      definition = create(:ticket_attribute_definition, project: project, visibility_rules: { 'ticket_type' => 'bug' },
                                                        validation_rules: { 'required' => true })
      allow(TicketAttributeDefinition::RuleShape).to receive(:readable).and_call_original
      allow(TicketAttributeDefinition::RuleShape).to receive(:whole?).and_call_original

      3.times { [definition.visible_for?(ticket), definition.required_for?(ticket), definition.strictly_required?] }

      %i[visibility_rules validation_rules].each do |column|
        expect(TicketAttributeDefinition::RuleShape).to have_received(:readable).with(column, anything).once
        expect(TicketAttributeDefinition::RuleShape).to have_received(:whole?).with(column, anything).once
      end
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
