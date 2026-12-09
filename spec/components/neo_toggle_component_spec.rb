# frozen_string_literal: true

require 'rails_helper'

# The switch of F7: a setting that takes effect at once. The state is the
# checkbox's own, drawn in CSS (components/neo_toggle.css); no script and no
# hard shadow (shadow_levels_guard_spec).
RSpec.describe NeoToggleComponent, type: :component do
  let(:name) { 'ticket_notifications[on_comment]' }
  let(:label) { 'Bei neuem Kommentar' }

  def switch
    page.find('input[role="switch"]', visible: :all)
  end

  it 'is a checkbox with the role of a switch, named by its label' do
    render_inline(described_class.new(name: name, label: label))

    expect(switch[:type]).to eq('checkbox')
    expect(switch[:value]).to eq('1')
    expect(switch).not_to be_checked
    expect(page).to have_css("##{switch[:'aria-labelledby']}", text: label)
  end

  it 'sends 0 when it is off, through a hidden field of the same name before it' do
    render_inline(described_class.new(name: name, label: label))

    inputs = page.all("input[name='#{name}']", visible: :all)
    expect(inputs.map { |input| [input[:type], input[:value]] }).to eq([%w[hidden 0], %w[checkbox 1]])
  end

  it 'is on when checked' do
    render_inline(described_class.new(name: name, label: label, checked: true))

    expect(switch).to be_checked
  end

  it 'makes the whole row its label' do
    render_inline(described_class.new(name: name, label: label))

    expect(page).to have_css("label.neo-toggle[for='#{switch[:id]}']", text: label)
  end

  it 'ties the description to the switch' do
    render_inline(described_class.new(name: name, label: label, description: 'Wenn jemand kommentiert'))

    expect(page).to have_css("##{switch[:'aria-describedby']}", text: 'Wenn jemand kommentiert')
  end

  it 'names no description without one' do
    render_inline(described_class.new(name: name, label: label))

    expect(switch[:'aria-describedby']).to be_nil
  end

  it 'keeps the label for a screen reader where the row does not show it' do
    render_inline(described_class.new(name: name, label: 'Dokument hinzugefügt, E-Mail', label_visible: false))

    expect(page).to have_css('label.neo-toggle--hidden-label')
    expect(page).to have_css("span.sr-only##{switch[:'aria-labelledby']}", text: 'Dokument hinzugefügt, E-Mail')
  end

  it 'disables the switch and its hidden field together' do
    render_inline(described_class.new(name: name, label: label, disabled: true))

    expect(page.all("input[name='#{name}']", visible: :all)).to all(be_disabled)
    expect(page).to have_css('label.neo-toggle--disabled')
  end

  it 'derives one id per name, or takes the one it is given' do
    render_inline(described_class.new(name: 'preferences[document_added][email][enabled]', label: label))
    expect(switch[:id]).to eq('toggle_preferences_document_added__email__enabled_')

    render_inline(described_class.new(name: name, label: label, id: 'own_id'))
    expect(switch[:id]).to eq('own_id')
  end

  it 'refuses a switch without a name to be heard by' do
    expect { described_class.new(name: name, label: '') }.to raise_error(ArgumentError)
  end

  it 'draws no shadow and loads no controller' do
    render_inline(described_class.new(name: name, label: label, checked: true))

    expect(page.native.to_html).not_to include('shadow')
    expect(page).to have_no_css('[data-controller]')
    expect(page).to have_no_css('[style]')
  end
end
