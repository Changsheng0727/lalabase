# frozen_string_literal: true

# An on/off setting as a box with a tick: the box of the lists (F11 of the
# Belegungstabelle, TimeSessionsHelper::TIME_LIST_CHECKBOX_CLASSES), ink while
# on, so a setting looks like every other tick of the application. No script:
# the state is the checkbox's own.
#
# The whole row is the label: the box first, then the name and an optional
# sentence below it. A screen reader hears a checkbox named by the label and
# described by the sentence. label_visible: false keeps the name for the screen
# reader only, for a box whose row and column name it on the screen already (a
# channel in a table of events); the label is then the hit area around the box.
#
# The form value: "1" while on, and a hidden "0" before it, so an unchecked
# box is sent as off (the Rails convention of check_box).
class NeoCheckboxComponent < ViewComponent::Base
  BOX_CLASSES = "neo-checkbox__box #{TimeSessionsHelper::TIME_LIST_CHECKBOX_CLASSES}".freeze

  def initialize(name:, label:, checked: false, description: nil, disabled: false, label_visible: true, id: nil)
    super()
    raise ArgumentError, 'a box needs a name to be heard by' if label.blank?

    @name = name
    @label = label
    @checked = checked
    @description = description
    @disabled = disabled
    @label_visible = label_visible
    @id = id
  end

  private

  attr_reader :name, :label, :description

  def checked? = @checked
  def disabled? = @disabled
  def label_visible? = @label_visible

  def checkbox_id
    @checkbox_id ||= @id || "checkbox_#{name.to_s.gsub(/[^a-zA-Z0-9_]/, '_')}"
  end

  def label_id = "#{checkbox_id}_label"
  def description_id = "#{checkbox_id}_description"

  def row_classes
    classes = ['neo-checkbox']
    classes << 'neo-checkbox--hidden-label' unless label_visible?
    classes << 'neo-checkbox--disabled' if disabled?
    classes.join(' ')
  end

  def input_attributes
    {
      type: 'checkbox', name: name, value: '1', id: checkbox_id,
      class: BOX_CLASSES, checked: checked?, disabled: disabled?,
      aria: { labelledby: label_id, describedby: (description_id if description.present?) }
    }
  end
end
