# frozen_string_literal: true

require 'rails_helper'

# What:  GET /api/v1/organisations names on every row whether conversations are
#        on there (conversations_enabled, API 1.18.0): the switch of the
#        organisation, or of the instance for all of them.
# Why:   a client shows its place for conversations only where the server has
#        one, and learns that from the list it reads anyway. The rows of the MCP
#        tool list_organisations come from the same listing and stay as they were.
RSpec.describe 'API V1 organisations conversations_enabled', :ci_guard, type: :request do
  include_context 'with conversations over a token'

  def list(pat = token_for(read_only: true))
    get '/api/v1/organisations', headers: bearer(pat)
  end

  def switch_of(organisation) = data.find { |row| row['id'] == organisation.id }&.fetch('conversations_enabled')

  it 'says for each organisation whether its conversations are on' do
    list

    expect(response).to have_http_status(:ok)
    expect(data.pluck('id')).to contain_exactly(north.id, south.id, quiet.id)
    expect([switch_of(north), switch_of(south), switch_of(quiet)]).to eq([true, true, false])
  end

  it 'says true for every organisation when the instance switches conversations on' do
    switch_conversations(on: true)

    list

    expect(data.pluck('conversations_enabled')).to eq([true, true, true])
  end

  it 'adds the field beside the fields of the listing and changes none of them' do
    list

    listing = PersonalAccessTokens::ReachListing.new(reach: token_for.reach).organisations.map(&:deep_stringify_keys)
    expect(data.map { |row| row.except('conversations_enabled') }).to eq(JSON.parse(listing.to_json))
    expect(data.map(&:keys)).to all(include('conversations_enabled'))
  end

  it 'leaves the shared listing, which the MCP tool answers, without the field' do
    listing = PersonalAccessTokens::ReachListing.new(reach: token_for.reach).organisations

    expect(listing.flat_map(&:keys).map(&:to_s)).not_to include('conversations_enabled')
  end

  it 'names the switch alone: an organisation the token reaches with some projects still says true' do
    project = in_org(north) { create(:project, organisation: north, name: 'Kiefernweg') }

    list(token_for(project_scopes: { north => [project] }))

    expect(switch_of(north)).to be(true)
  end

  it 'lists only the organisations of the token' do
    list(token_for(organisations: [quiet]))

    expect(data.pluck('id')).to eq([quiet.id])
    expect(switch_of(quiet)).to be(false)
  end
end
