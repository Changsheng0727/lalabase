# frozen_string_literal: true

require 'rails_helper'

# What:  The forms page of the style guide (development only, StyleGuideController#forms)
#        renders every sample.
# Type:  View spec (the routes of the style guide exist in development only).
# Why:   The page shows the components with the keywords they take. The samples of the
#        on/off setting still passed `size:` and `interactive:` after its component had
#        lost them, and raised ArgumentError: the page broke for everybody who opened it.
RSpec.describe 'style_guide/forms', type: :view do
  it 'renders the samples of the on/off setting, each as a checkbox' do
    assign(:demo_people, [User.new(id: SecureRandom.uuid, first_name: 'Anna', last_name: 'Beispiel',
                                   email_visibility: 'none', email: 'anna@example.com')])

    render template: 'style_guide/forms', layout: false

    expect(rendered).to include('name="account[two_factor]"', 'name="notifications[push]"',
                                'name="demo[mention][email]"')
    expect(Nokogiri::HTML(rendered).css('[role="switch"]')).to be_empty
  end
end
