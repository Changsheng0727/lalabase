# frozen_string_literal: true

require 'rails_helper'

# The two rule columns of a ticket field have a shape. Each column is a hash; of the keys
# the code reads, ticket_type and has_attribute are a text, attribute_equals and
# required_if are a pair of `attribute` (a text) and `value` (a text, a number, true or
# false), required is true or false (or the text the form sends for them), and the
# number keys are a single value. Keys the code does not read are left alone.
#
# A rule of another shape is not saved, and one stored anyway counts as not set:
# visible_for?, required_for? and strictly_required? answer as for a row without it.
# One exception: a required_if of another shape is a condition that cannot hold, so the
# field is not required. Read as not set, it would make the field required for every ticket.
module TicketFieldRuleShapes
  CONDITION = { 'attribute' => 'kind', 'value' => 'bug' }.freeze

  SHAPES = {
    'a text' => 'x',
    'a list' => ['x'],
    'a hash' => { 'a' => 'x' },
    'a list of hashes' => [{ 'a' => 'x' }],
    'a number' => 1,
    'true' => true,
    'nil' => nil,
    'a condition' => CONDITION,
    'a condition with a number' => { 'attribute' => 'points', 'value' => 3 },
    'a condition with false' => { 'attribute' => 'done', 'value' => false },
    'a condition naming a list' => { 'attribute' => ['kind'], 'value' => 'bug' },
    'a condition comparing a list' => { 'attribute' => 'kind', 'value' => ['bug'] },
    'a condition comparing a hash' => { 'attribute' => 'kind', 'value' => { 'a' => 'bug' } },
    'a condition without a value' => { 'attribute' => 'kind' }
  }.freeze

  CONDITION_SHAPES = ['a condition', 'a condition with a number', 'a condition with false'].freeze
  SCALAR_SHAPES = ['a text', 'a number', 'true'].freeze

  # Column, key, and the shapes that are saved. Every other shape of SHAPES is refused.
  KEYS = [
    ['visibility_rules', 'ticket_type', ['a text']],
    ['visibility_rules', 'has_attribute', ['a text']],
    ['visibility_rules', 'attribute_equals', CONDITION_SHAPES],
    ['validation_rules', 'required', ['true']],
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
      double('ticket', ticket_type: 'bug', custom_attributes: { 'kind' => 'bug', 'x' => 'set', 'points' => 3, 'done' => false })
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
  end
end
