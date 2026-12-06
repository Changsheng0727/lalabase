# frozen_string_literal: true

require 'rails_helper'

# What: the search parameter q in both log lines of a request that can carry its query:
#   the request line (Request#filtered_path) and the "Redirected to" line
#   (Response#filtered_location), config/initializers/filter_parameter_logging.rb.
# Why: a search of the people directory may hold an email or a street address. Rails 8.1
#   parses a query at "&" only, so a raw ";" stays inside the value of q, but both log
#   representations split the query at ";" as well and filtered only the part up to it.
#   The request line was fixed with the token door (API 1.19); the location of a redirect
#   still logged the text behind the ";" (the move of a page to the main host copies the
#   whole query into its location).
RSpec.describe 'Search terms in the request log', :ci_guard, type: :request do
  let(:domain) { 'example.test' }
  let(:search) { 'Lager;private%40example.com;Nord' }

  # The locations as the log subscriber of Action Controller reads them.
  def logged_locations(&)
    locations = []
    callback = ->(event) { locations << event.payload[:location] }
    ActiveSupport::Notifications.subscribed(callback, 'redirect_to.action_controller', &)
    locations
  end

  def response_to(location)
    ActionDispatch::Response.new.tap do |response|
      response.request = ActionDispatch::TestRequest.create
      response.location = location
    end
  end

  it 'redacts a search behind a raw semicolon in the location of a redirect, and in the request line' do
    allow(Organisations::Hosts).to receive(:parent_domain).and_return(domain)
    OrganisationSubdomain.create!(organisation: create(:organisation), subdomain: 'kunde')
    host! "kunde.#{domain}"

    locations = logged_locations { get "/people?page=2&q=#{search}&per_page=10" }

    # The redirect itself keeps the search: only the log line is redacted.
    expect(response).to have_http_status(:found)
    expect(response.location).to eq("http://#{domain}/people?page=2&q=#{search}&per_page=10")
    expect(locations).to eq(["http://#{domain}/people?page=2&q=[FILTERED]&per_page=10"])
    expect(request.filtered_path).to eq('/people?page=2&q=[FILTERED]&per_page=10')
  end

  it 'redacts the encoded key and keeps the fragment and every other parameter of a location' do
    {
      "https://#{domain}/people?q=#{search}" => "https://#{domain}/people?q=[FILTERED]",
      "https://#{domain}/people?%71=#{search}&page=3#karte" => "https://#{domain}/people?%71=[FILTERED]&page=3#karte",
      "https://#{domain}/people?page=3;q=#{search}" => "https://#{domain}/people?page=3;q=[FILTERED]",
      "https://#{domain}/people?page=3;sort=name" => "https://#{domain}/people?page=3;sort=name"
    }.each do |location, logged|
      expect(response_to(location).filtered_location).to eq(logged), location
    end
  end
end
