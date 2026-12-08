# frozen_string_literal: true

# A people field (Neo::PeopleFieldComponent) in a browser: "An" of the form that starts
# a conversation. Somebody is chosen the way a person does it, from the list the field
# opens; the chosen stand in the field as chips.
module PeopleFieldHelpers
  def people_field_option(person) = "[data-people-field-option][data-value='#{person.id}']"
  def people_field_chip(person) = "[data-people-field-chip='person'][data-value='#{person.id}']"

  # Opens the list of the field and takes the person's row. Waits for the part of the
  # form that offers the person (a frame may still be loading it) and for its script.
  def pick_person(person, field: 'conversation_recipient_search')
    option = people_field_option(person)
    expect(page).to have_css(option, visible: :all)
    wait_for_stimulus("[data-controller~='neo-people-field']:has(#{option})", 'neo-people-field')
    find_by_id(field).click
    find(option).click
    expect(page).to have_css(people_field_chip(person))
  end
end

# The same field as a request spec reads it, in the markup of an answer (a Nokogiri
# node). Who is OFFERED are the rows of the list; who is CHOSEN are the chips, each with
# the hidden field the form sends. The shell of a new chip stands in a <template> with a
# field of the same name: read the chips, never every field of that name.
module PeopleFieldMarkup
  CHIPS = '[data-neo-people-field-target="chips"]'

  def people_field_offered(node) = node.css('[data-people-field-option]').pluck('data-value')
  def people_field_chosen(node) = node.css("#{CHIPS} [data-people-field-chip='person'] input[type='hidden']").pluck('value')
  def people_field_addresses(node) = node.css("#{CHIPS} [data-people-field-chip='address'] input[type='hidden']").pluck('value')
end

RSpec.configure do |config|
  config.include PeopleFieldHelpers, type: :system
  config.include PeopleFieldMarkup, type: :request
end
