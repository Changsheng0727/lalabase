# frozen_string_literal: true

require 'rails_helper'

# A directory search can contain personal data. Exercise the Rails log subscribers
# as well as the response, including failures before the controller action runs.
RSpec.describe 'Directory search request logging', :ci_guard, type: :request do
  let(:token) { create(:personal_access_token, all_organisations: true, user: create(:user, language_preference: 'en')) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}", 'Accept' => 'application/json' } }

  def capture_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    Rails.logger.broadcast_to(logger)
    yield
    io.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  shared_examples 'an unreadable query' do
    it 'returns the fixed API error and keeps the submitted value out of the log' do
      log = capture_log { get "/api/v1/people?#{query}", headers: headers }

      expect(response).to have_http_status(:bad_request)
      expect(response.media_type).to eq('application/json')
      expect(response.parsed_body).to eq('error' => 'bad_request', 'code' => 'invalid_input',
                                         'message' => I18n.t('services.all_people_api.invalid_query', locale: :en))
      expect(log).to include('Started GET')
      expect(log).not_to include('DirectoryMarker')
    end
  end

  context 'when the client supplies conflicting shapes for q' do
    let(:query) { 'q=DirectoryMarker&q%5B%5D=other' }

    include_examples 'an unreadable query'
  end

  context 'when a search was sent in a legacy character encoding' do
    let(:query) { URI.encode_www_form(q: 'DirectoryMarker Müller'.encode(Encoding::ISO_8859_1)) }

    include_examples 'an unreadable query'
  end

  it 'authenticates the token even when the query cannot be decoded' do
    get '/api/v1/people?q=one&q%5B%5D=other'

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body).to eq('error' => 'unauthorized', 'code' => 'unauthorized')
  end

  it 'filters the destination of a routing redirect and sends the original Location header' do
    org = SecureRandom.uuid
    query = 'q=DirectoryMarker&page=2'
    log = capture_log { get "/org/#{org}/notifications?#{query}" }

    expect(response).to have_http_status(:moved_permanently)
    expect(URI(response.location).query).to eq(query)
    expect(log).to include('/notifications?q=[FILTERED]&page=2', '/inbox?q=[FILTERED]&page=2')
    expect(log).not_to include('DirectoryMarker')
  end

  it 'filters the whole search in a controller redirect across organisation hosts' do
    allow(Organisations::Hosts).to receive(:parent_domain).and_return('example.test')
    OrganisationSubdomain.create!(organisation: create(:organisation), subdomain: 'kunde')
    host! 'kunde.example.test'
    query = 'q=Office;DirectoryMarker&page=2'
    log = capture_log { get "/people?#{query}" }

    expect(response).to redirect_to("http://example.test/people?#{query}")
    expect(log).to include('Redirected to http://example.test/people?q=[FILTERED]&page=2')
    expect(log).not_to include('DirectoryMarker')
  end

  it 'filters the encoded key of a redirect destination and keeps its fragment and every other parameter' do
    search = 'Lager;private%40example.com;Nord'
    {
      "https://example.test/people?q=#{search}" => 'https://example.test/people?q=[FILTERED]',
      "https://example.test/people?%71=#{search}&page=3#karte" => 'https://example.test/people?%71=[FILTERED]&page=3#karte',
      "https://example.test/people?page=3;q=#{search}" => 'https://example.test/people?page=3;q=[FILTERED]',
      'https://example.test/people?page=3;sort=name' => 'https://example.test/people?page=3;sort=name'
    }.each do |location, logged|
      redirect = ActionDispatch::Response.new
      redirect.request = ActionDispatch::TestRequest.create
      redirect.location = location

      expect(redirect.filtered_location).to eq(logged), location
    end
  end
end
