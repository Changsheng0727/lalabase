# frozen_string_literal: true

require 'rails_helper'

# What: Neo::PeopleFieldComponent, the field that holds several people as chips, with a
#   list of the people below it ("An" of the form that starts a conversation).
# Type: component spec, rendered inline. The list renders HIDDEN (focus opens it), so its
#   rows are read with visible: :all.
# Why: what the form sends is what stands in the field, so a chosen person must be a chip
#   with a hidden field and nobody else may have one; the list must offer exactly the
#   people handed in, found by the name and the address they SHOW (a hidden login
#   address in the markup would tell it to everybody who opens the form); and a field
#   that takes no addresses must have no way to make one.
RSpec.describe Neo::PeopleFieldComponent, type: :component do
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin', email: 'ada.login@example.com', email_visibility: 'none') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser', email: 'ben@example.com', email_visibility: 'login') }
  let(:people) { [ada, ben] }
  let(:token) { described_class::ADDRESS_TOKEN }
  let(:addresses) do
    { name: 'conversation[invite_emails][]', values: [], max: 3, max_length: 255, own: ['ich@example.com'],
      offer: "#{token} einladen", remove: "Einladung an #{token} entfernen", chip: 'Einladung', full: 'Höchstens 3.' }
  end

  def field(**options)
    render_inline(described_class.new(name: 'conversation[recipient_ids][]', people: people, input_id: 'to_field',
                                      label: 'Name suchen', **options))
  end

  def options = page.all('[role="option"][data-people-field-option]', visible: :all)

  it 'is one combobox with its list, named by the label, with the label as placeholder while it is empty' do
    field(described_by: 'a-hint')

    input = page.find_by_id('to_field')
    expect(input[:role]).to eq('combobox')
    expect(input['aria-controls']).to eq('to_field_list')
    expect(input['aria-expanded']).to eq('false')
    expect(input['aria-describedby']).to eq('a-hint')
    expect(input[:placeholder]).to eq('Name suchen')
    expect(page).to have_css('label[for="to_field"]', text: 'Name suchen', visible: :all)
    expect(page).to have_css('#to_field_list[role="listbox"]', visible: :all)
    expect(page).to have_css('[data-controller="neo-people-field"]')
  end

  it 'lists exactly the people handed in, in their order, each with avatar and name' do
    field

    expect(options.map { |row| row['data-value'] }).to eq([ada.id, ben.id])
    expect(options.first).to have_css('.neo-user-avatar', visible: :all)
    expect(options.first).to have_text(:all, 'Ada Autorin')
    expect(options.map { |row| row['aria-selected'] }).to eq(%w[false false])
  end

  # The list is found by the address a person shows. Ada shows none: her login address
  # stands nowhere in the markup, not as text and not in an attribute.
  it 'names only the address a person shows' do
    field

    expect(options.to_h { |row| [row['data-value'], row['data-shown-email']] }).to eq(ada.id => '', ben.id => 'ben@example.com')
    expect(options.last).to have_text(:all, 'ben@example.com')
    expect(rendered_content).not_to include('ada.login@example.com')
  end

  it 'draws nobody as chosen and sends nothing until somebody is' do
    field

    expect(page).to have_no_css('[data-neo-people-field-target="chips"] [data-people-field-chip]', visible: :all)
    expect(page.all('[data-neo-people-field-target="chips"] input', visible: :all)).to be_empty
    expect(options.map { |row| row[:class].split.include?('hidden') }).to eq([false, false])
  end

  it 'draws a chosen person as a chip with a hidden field, and leaves them out of the list' do
    field(selected_ids: [ben.id])

    chip = page.find('[data-neo-people-field-target="chips"] [data-people-field-chip="person"]', visible: :all)
    expect(chip['data-value']).to eq(ben.id)
    expect(chip).to have_text(:all, 'Ben Leser')
    expect(chip.find('input[type="hidden"]', visible: :all).then { |input| [input[:name], input[:value]] })
      .to eq(['conversation[recipient_ids][]', ben.id])
    expect(chip).to have_css("button[aria-label='#{I18n.t('components.neo_tag.remove', name: 'Ben Leser')}']", visible: :all)
    expect(options.map { |row| row[:class].split.include?('hidden') }).to eq([false, true])
    # Beside a chip the placeholder would be cut off: the label alone names the field.
    expect(page.find_by_id('to_field')[:placeholder]).to be_nil
  end

  it 'leaves out an id that names nobody of the people handed in' do
    stranger = create(:user)
    field(selected_ids: [stranger.id, 'no-id'])

    expect(page).to have_no_css('[data-neo-people-field-target="chips"] [data-people-field-chip]', visible: :all)
  end

  it 'takes no address unless told to: no offer row, no chip to copy' do
    field

    expect(page).to have_no_css('[data-neo-people-field-target="offer"]', visible: :all)
    expect(page).to have_no_css('template[data-neo-people-field-target="addressChip"]', visible: :all)
    expect(page).to have_css('template[data-neo-people-field-target="personChip"]', visible: :all)
  end

  it 'offers an address as the last row of the list where it takes addresses, and hands the limits to the script' do
    field(addresses: addresses)

    rows = page.all('#to_field_list [role="option"]', visible: :all)
    expect(rows.last['data-neo-people-field-target']).to eq('offer')
    expect(rows.last[:class].split).to include('hidden')
    root = page.find('[data-controller="neo-people-field"]')
    expect(root['data-neo-people-field-offer-value']).to eq("#{token} einladen")
    expect(root['data-neo-people-field-max-value']).to eq('3')
    expect(root['data-neo-people-field-max-length-value']).to eq('255')
    expect(JSON.parse(root['data-neo-people-field-own-value'])).to eq(['ich@example.com'])
    expect(root['data-neo-people-field-full-value']).to eq('Höchstens 3.')
    expect(page).to have_css('template[data-neo-people-field-target="addressChip"]', visible: :all)
  end

  it 'draws an address held already as a dashed chip with its own field' do
    field(addresses: addresses.merge(values: ['gast@example.com']))

    chip = page.find('[data-neo-people-field-target="chips"] [data-people-field-chip="address"]', visible: :all)
    expect(chip[:class].split).to include('border-dashed')
    expect(chip).to have_text(:all, 'Einladung')
    expect(chip).to have_text(:all, 'gast@example.com')
    expect(chip.find('input[type="hidden"]', visible: :all).then { |input| [input[:name], input[:value]] })
      .to eq(['conversation[invite_emails][]', 'gast@example.com'])
    expect(chip).to have_css("button[aria-label='Einladung an gast@example.com entfernen']", visible: :all)
    expect(page.find_by_id('to_field')[:placeholder]).to be_nil
  end

  # An address is text somebody typed: it is drawn as text and fills no place of a
  # sentence a second time.
  it 'draws an address as text, also one that reads like markup or a pattern' do
    field(addresses: addresses.merge(values: ['a\\0<b>@example.com']))

    chip = page.find('[data-people-field-chip="address"]', visible: :all)
    expect(chip.find('[data-people-field-address]', visible: :all).text(:all)).to eq('a\\0<b>@example.com')
    expect(chip.find('button', visible: :all)['aria-label']).to eq('Einladung an a\\0<b>@example.com entfernen')
  end
end
