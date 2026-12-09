# frozen_string_literal: true

# An on/off setting that takes effect at once (F7 of the Belegungstabelle): a
# capsule with a travelling knob, cobalt while on. One size, no shadow (a hard
# shadow means "the main action", rule 5) and no script: the look follows the
# checkbox through CSS (components/neo_toggle.css).
#
# The whole row is the label: the name, an optional sentence below it, the
# switch at the end. A screen reader hears a switch (role="switch") named by
# the label and described by the sentence. label_visible: false keeps the name
# for the screen reader only, for a switch whose row and column name it on the
# screen already (a channel in a table of events).
#
# The form value: "1" while on, and a hidden "0" before it, so an unchecked
# switch is sent as off (the Rails convention of check_box).
class NeoToggleComponent < ViewComponent::Base
  def initialize(name:, label:, checked: false, description: nil, disabled: false, label_visible: true, id: nil)
    super()
    raise ArgumentError, 'a switch needs a name to be heard by' if label.blank?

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

  def toggle_id
    @toggle_id ||= @id || "toggle_#{name.to_s.gsub(/[^a-zA-Z0-9_]/, '_')}"
  end

  def label_id = "#{toggle_id}_label"
  def description_id = "#{toggle_id}_description"

  def row_classes
    classes = ['neo-toggle']
    classes << 'neo-toggle--hidden-label' unless label_visible?
    classes << 'neo-toggle--disabled' if disabled?
    classes.join(' ')
  end

  def input_attributes
    {
      type: 'checkbox', role: 'switch', name: name, value: '1', id: toggle_id,
      class: 'neo-toggle__input', checked: checked?, disabled: disabled?,
      aria: { labelledby: label_id, describedby: (description_id if description.present?) }
    }
  end
end
