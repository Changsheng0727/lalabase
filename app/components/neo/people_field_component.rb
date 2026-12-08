# frozen_string_literal: true

module Neo
  # A field that takes several people, like "To" of a mail program: whoever is chosen
  # stands in the field as a chip, and typing opens a list of the people below it, narrowed
  # by what is typed. The list and its keys follow NeoAutosuggestComponent (arrow keys,
  # Enter takes the marked row, Escape closes), a row is the avatar and name of the people
  # menu in the ticket head. "An" of the form that starts a conversation is its first user.
  # Behaviour: neo_people_field_controller.js; rules: lib/people_field.js.
  #
  # The people are handed in and listed in the page: nothing is looked up while somebody
  # types, so the field tells nothing the page did not hold already. A row is found by
  # the name as the reader sees it, by the whole name and by the address the person SHOWS
  # (User#shown_email), never by a login address that is hidden.
  #
  # What the form sends is what stands in the field: every chip carries its own hidden
  # field (`name` for a person's id). A chip leaves with its ✕ or with Backspace in the
  # empty field; the person is listed again then.
  #
  # name:         the field name of a chosen person's id (`conversation[recipient_ids][]`)
  # people:       the users the field offers, in the order to list them; preload
  #               `avatar_attachment: :blob`, or every row asks for its picture
  # selected_ids: the ids chosen already (a form drawn again); others than `people` are left out
  # input_id:     the id of the text field, for a label or a spec
  # label:        the field's accessible name and, while no chip stands, its placeholder
  # described_by: the id of a hint that stands outside the component
  # addresses:    nil, or what lets the field also take an address nobody listed shows, as a
  #               dashed chip of its own (an invitation). A hash:
  #               name: the field name of an address, values: the addresses held already,
  #               max: the most one write takes, max_length: the longest address,
  #               own: the reader's own addresses (never offered),
  #               offer: / remove: texts with %{address}, chip: the word on the chip,
  #               full: what the list says once `max` is reached
  class PeopleFieldComponent < ViewComponent::Base
    BOX_CLASSES = 'flex w-full cursor-text flex-wrap items-center gap-1.5 rounded-lg border border-cream-400 ' \
                  'bg-surface-raised px-2 py-1.5 text-sm text-heading focus-within:border-ink ' \
                  'focus-within:ring-1 focus-within:ring-ink'
    FIELD_CLASSES = 'min-w-[9rem] flex-1 border-0 bg-transparent p-0 py-0.5 text-sm text-heading ' \
                    'placeholder:text-faint focus:outline-none focus:ring-0'
    DROPDOWN_CLASSES = 'absolute left-0 right-0 top-full z-dropdown mt-1 max-h-60 overflow-auto rounded-lg ' \
                       'border border-cream-300 bg-surface-raised shadow-sm'
    ROW_CLASSES = 'flex cursor-pointer items-center px-3 py-1.5 text-sm text-heading hover:bg-cream-100 ' \
                  'aria-selected:bg-cream-200'
    OPTION_CLASSES = "#{ROW_CLASSES} justify-between gap-3".freeze
    OFFER_CLASSES = "#{ROW_CLASSES} gap-2".freeze
    CHIP_CLASSES = 'inline-flex max-w-full items-center gap-1.5 rounded border px-1.5 py-0.5 text-xs text-heading'
    PERSON_CHIP_CLASSES = "#{CHIP_CLASSES} border-cream-300 bg-cream-100".freeze
    ADDRESS_CHIP_CLASSES = "#{CHIP_CLASSES} border-dashed border-ink".freeze
    REMOVE_CLASSES = 'text-muted hover:text-heading'
    # Places the script fills in (lib/people_field.js, filled), not format strings.
    NAME_TOKEN = '%{name}' # rubocop:disable Style/FormatStringToken
    ADDRESS_TOKEN = '%{address}' # rubocop:disable Style/FormatStringToken

    def initialize(name:, people:, input_id:, label:, selected_ids: [], described_by: nil, addresses: nil)
      super()
      @name = name
      @people = people
      @input_id = input_id
      @label = label
      @selected_ids = Array(selected_ids).map(&:to_s)
      @described_by = described_by
      @addresses = addresses
    end

    private

    attr_reader :name, :people, :input_id, :label, :described_by, :addresses

    def addresses? = addresses.present?

    def list_id = "#{input_id}_list"

    def option_id(person) = "#{input_id}_option_#{person.id}"

    def offer_id = "#{input_id}_offer"

    def chosen
      @chosen ||= people.select { |person| @selected_ids.include?(person.id.to_s) }
    end

    def chosen?(person) = chosen.include?(person)

    def held_addresses = addresses? ? Array(addresses[:values]) : []

    def chips? = chosen.any? || held_addresses.any?

    # The placeholder shows while the field is empty of chips: beside a chip it would be
    # cut off, and the label names the field either way.
    def placeholder = chips? ? nil : label

    def controller_values
      values = { remove: t('components.neo_tag.remove', name: NAME_TOKEN), placeholder: label,
                 empty: t('components.neo_people_field.empty'), chosen: t('components.neo_people_field.chosen'),
                 pending: t('components.neo_people_field.pending') }
      values.merge!(address_values) if addresses?
      values.transform_keys { |key| "neo_people_field_#{key}_value" }
    end

    def address_values
      { offer: addresses[:offer], address_remove: addresses[:remove], full: addresses[:full],
        max: addresses[:max], max_length: addresses[:max_length], own: Array(addresses[:own]).to_json }
    end

    # Avatar and name of a person, the pair of the people menu in the ticket head. A chip
    # the script makes is filled with a copy of this node from the person's row.
    def person_mark(person)
      tag.span(helpers.viewer_user_chip(person, size: :xs), class: 'min-w-0 truncate', data: { people_field_person: true })
    end

    # A chosen person. Without a person it is the shell the script fills in.
    def person_chip(person = nil)
      tag.li(class: PERSON_CHIP_CLASSES, data: { people_field_chip: 'person', value: person&.id }) do
        safe_join([
                    person ? person_mark(person) : tag.span(class: 'min-w-0 truncate', data: { people_field_person: true }),
                    hidden_field_tag(name, person&.id, id: nil),
                    remove_button(person ? t('components.neo_tag.remove', name: person.display_name) : '')
                  ])
      end
    end

    # An address taken as an entry of its own. Without an address it is the shell the
    # script fills in.
    def address_chip(address = '')
      tag.li(class: ADDRESS_CHIP_CLASSES, data: { people_field_chip: 'address', value: address }) do
        safe_join([
                    tag.i(class: 'bi bi-envelope', aria: { hidden: true }),
                    tag.span(addresses[:chip], class: 'font-medium'),
                    tag.span(address, class: 'truncate', data: { people_field_address: true }),
                    hidden_field_tag(addresses[:name], address, id: nil),
                    remove_button(addresses[:remove].to_s.gsub(ADDRESS_TOKEN) { address })
                  ])
      end
    end

    def remove_button(label)
      tag.button(type: 'button', class: REMOVE_CLASSES, title: label, aria: { label: label },
                 data: { action: 'neo-people-field#remove' }) do
        tag.i(class: 'bi bi-x-lg', aria: { hidden: true })
      end
    end
  end
end
