# frozen_string_literal: true

require 'rails_helper'

# An on/off setting as a box with a tick: the box of the lists (F11), not a
# capsule with a knob. The state is the checkbox's own; no script and no hard
# shadow (shadow_levels_guard_spec).
RSpec.describe NeoCheckboxComponent, type: :component do
  let(:name) { 'ticket_notifications[on_comment]' }
  let(:label) { 'Bei neuem Kommentar' }

  def box
    page.find('input[type="checkbox"]')
  end

  it 'is a checkbox named by its label, and no switch' do
    render_inline(described_class.new(name: name, label: label))

    expect(box[:value]).to eq('1')
    expect(box).not_to be_checked
    expect(box[:role]).to be_nil
    expect(page).to have_css("##{box[:'aria-labelledby']}", text: label)
  end

  it 'draws the box of the lists, visible on the page' do
    render_inline(described_class.new(name: name, label: label))

    expect(box[:class].split).to include(*TimeSessionsHelper::TIME_LIST_CHECKBOX_CLASSES.split)
    expect(box[:class].split).not_to include('sr-only')
  end

  it 'sends 0 when it is off, through a hidden field of the same name before it' do
    render_inline(described_class.new(name: name, label: label))

    inputs = page.all("input[name='#{name}']", visible: :all)
    expect(inputs.map { |input| [input[:type], input[:value]] }).to eq([%w[hidden 0], %w[checkbox 1]])
  end

  it 'is on when checked' do
    render_inline(described_class.new(name: name, label: label, checked: true))

    expect(box).to be_checked
  end

  it 'makes the whole row its label, the box before the text' do
    render_inline(described_class.new(name: name, label: label))

    expect(page).to have_css("label.neo-checkbox[for='#{box[:id]}']", text: label)
    expect(page).to have_css('label.neo-checkbox > input[type="checkbox"]:first-child + .neo-checkbox__text')
  end

  it 'ties the description to the box' do
    render_inline(described_class.new(name: name, label: label, description: 'Wenn jemand kommentiert'))

    expect(page).to have_css("##{box[:'aria-describedby']}", text: 'Wenn jemand kommentiert')
  end

  it 'names no description without one' do
    render_inline(described_class.new(name: name, label: label))

    expect(box[:'aria-describedby']).to be_nil
  end

  it 'keeps the label for a screen reader where the row does not show it' do
    render_inline(described_class.new(name: name, label: 'Dokument hinzugefügt, E-Mail', label_visible: false))

    expect(page).to have_css('label.neo-checkbox--hidden-label')
    expect(page).to have_css("span.sr-only##{box[:'aria-labelledby']}", text: 'Dokument hinzugefügt, E-Mail')
  end

  it 'disables the box and its hidden field together' do
    render_inline(described_class.new(name: name, label: label, disabled: true))

    expect(page.all("input[name='#{name}']", visible: :all)).to all(be_disabled)
    expect(page).to have_css('label.neo-checkbox--disabled')
  end

  it 'derives one id per name, or takes the one it is given' do
    render_inline(described_class.new(name: 'preferences[document_added][email][enabled]', label: label))
    expect(box[:id]).to eq('checkbox_preferences_document_added__email__enabled_')

    render_inline(described_class.new(name: name, label: label, id: 'own_id'))
    expect(box[:id]).to eq('own_id')
  end

  it 'refuses a box without a name to be heard by' do
    expect { described_class.new(name: name, label: '') }.to raise_error(ArgumentError)
  end

  it 'draws no shadow, no accent colour of its own and loads no controller' do
    render_inline(described_class.new(name: name, label: label, checked: true))

    markup = page.native.to_html
    expect(markup).not_to include('shadow')
    expect(markup).not_to include('cobalt')
    expect(page).to have_no_css('[data-controller]')
    expect(page).to have_no_css('[style]')
  end
end
