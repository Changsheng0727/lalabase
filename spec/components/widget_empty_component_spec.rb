# frozen_string_literal: true

require 'rails_helper'

# What: WidgetEmptyComponent — the shared "nothing to show" line for overview widget empty branches.
# Why:  Emptiness is QUIET, not a prominent bordered box, and it stands where the widget's content
#       would stand. These assertions are the regression guard: re-introducing border/fill chrome,
#       or centring the line in its slot, must break the test.
RSpec.describe WidgetEmptyComponent, type: :component do
  it 'renders the message as one muted line' do
    render_inline(described_class.new(message: 'Keine offenen Tickets'))

    expect(page).to have_css('div.text-muted.text-sm', text: 'Keine offenen Tickets')
  end

  it 'starts at the left edge, under the heading of its widget' do
    # Until 2026-12-04 the line was centred with room above and below: in a slot four units wide it
    # stood far from its heading, in the middle of an empty area.
    node = render_inline(described_class.new(message: 'Nichts zu tun')).css('div').first

    expect(node['class'].split).not_to include('text-center')
    expect(node['class'].split.grep(/\A(py|pt|pb|p)-/)).to be_empty
  end

  it 'is borderless and unfilled (not a boxed empty card)' do
    render_inline(described_class.new(message: 'Nichts zu tun'))

    expect(page).to have_no_css('.border')
    expect(page).to have_no_css('.bg-cream-50')
  end
end
