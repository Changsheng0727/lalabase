# frozen_string_literal: true

require 'rails_helper'

# What:  GET /api/v1/organisations/:organisation_id/conversation_recipients (API
#        1.20, conversations.recipients): whom the token's owner may write to in a
#        new conversation of one organisation, by name, with a search and pages.
# Why:   the list is the people of the web form (Conversations::Recipients) and
#        nobody else. An organisation holds people who must not learn of each
#        other: an external member of one project must not find the members of
#        another project, neither as a row nor in the total. The organisation is
#        opened by the doors of the conversations, and every refusal is the one 404.
# How:   each refusal stands beside the same request getting through.
RSpec.describe 'API V1 conversation recipients', :ci_guard, type: :request do
  include_context 'with conversations over a token'

  let(:project_a) { in_org(north) { create(:project, organisation: north, name: 'Projekt Ahorn') } }
  let(:project_b) { in_org(north) { create(:project, organisation: north, name: 'Projekt Birke') } }
  # An external member of one project, a partner in the same project, a member of another one.
  let(:external) { member_with_project('Eva', 'Extern', project_a) }
  let(:partner) { member_with_project('Paul', 'Partner', project_a) }
  let(:other_side) { member_with_project('Bea', 'Beispiel', project_b) }

  before { Prosopite.pause { [external, partner, other_side] } }

  def member_with_project(first_name, last_name, project)
    Prosopite.pause do
      create(:user, first_name: first_name, last_name: last_name).tap do |user|
        make_token_owner_a_member(user, north, projects: [project])
      end
    end
  end

  def recipients(organisation = north, pat = token_for, **query)
    id = organisation.is_a?(String) ? organisation : organisation.id
    get "/api/v1/organisations/#{id}/conversation_recipients", params: query, headers: bearer(pat)
  end

  def names = data.pluck('name')

  describe 'who is listed' do
    it 'lists a person without a project the account admins, by name, with id and name only' do
      recipients(north, token_for(reader))

      expect(response).to have_http_status(:ok)
      expect(data).to eq([{ 'id' => author.id, 'name' => 'Ada Autorin', 'picture' => nil },
                          { 'id' => third.id, 'name' => 'Ben Dritter', 'picture' => nil }])
      expect(meta).to eq('page' => 1, 'per_page' => 25, 'total' => 2)
    end

    it 'names the picture of every person it lists, in one go (API 1.27.0)' do
      give_picture(author)
      give_picture(third)

      recipients(north, token_for(reader))

      expect_picture_of(data.find { |entry| entry['id'] == author.id }['picture'], author)
      expect_picture_of(data.find { |entry| entry['id'] == third.id }['picture'], third)
    end

    it 'lists an external member the people of their project and the account admins, never a member of another project' do
      recipients(north, token_for(external, organisations: [north]))

      expect(names).to eq(['Ada Autorin', 'Ben Dritter', 'Paul Partner'])
      expect(meta['total']).to eq(3)
      # The counterpart: an account admin is listed that member of the other project.
      recipients(north, token_for(author))
      expect(names).to include('Bea Beispiel')
    end

    it 'lists an account admin every active member but themselves' do
      recipients(north, token_for(author))

      expect(names).to eq(['Bea Beispiel', 'Ben Dritter', 'Eva Extern', 'Lea Leserin', 'Paul Partner'])
      expect(meta['total']).to eq(5)
    end

    it 'leaves out a person whose membership ended' do
      deactivate!(north, partner)

      recipients(north, token_for(external, organisations: [north]))

      expect(names).to eq(['Ada Autorin', 'Ben Dritter'])
      expect(meta['total']).to eq(2)
    end
  end

  describe 'the search q' do
    it 'narrows by a part of the name in any case, and the total counts the narrowed people' do
      recipients(north, token_for(author), q: 'BE')

      expect(names).to eq(['Bea Beispiel', 'Ben Dritter'])
      expect(meta).to eq('page' => 1, 'per_page' => 25, 'total' => 2)
    end

    it 'never finds a person the owner may not see, also by the full name' do
      recipients(north, token_for(external, organisations: [north]), q: 'Bea Beispiel')

      expect(response).to have_http_status(:ok)
      expect(data).to eq([])
      expect(meta['total']).to eq(0)
      # The counterpart: the account admin finds her.
      recipients(north, token_for(author), q: 'Bea Beispiel')
      expect(names).to eq(['Bea Beispiel'])
    end

    it 'never finds the owner' do
      recipients(north, token_for(author), q: 'ada')

      expect(data).to eq([])
      # The counterpart: somebody else finds her.
      recipients(north, token_for(reader), q: 'ada')
      expect(names).to eq(['Ada Autorin'])
    end

    it 'is the first page by name for an empty or a blank q' do
      recipients(north, token_for(author))
      unsearched = response.parsed_body

      each_request(['', '   ']) do |blank|
        recipients(north, token_for(author), q: blank)
        expect(response.parsed_body).to eq(unsearched)
      end
    end

    it 'takes % and _ as the characters they are' do
      recipients(north, token_for(author), q: '%')

      expect(data).to eq([])
      expect(meta['total']).to eq(0)
    end
  end

  describe 'pages' do
    before do
      Prosopite.pause do
        in_org(south) do
          role = create(:role, organisation: south)
          30.times do |index|
            user = create(:user, first_name: 'Person', last_name: format('%02d', index + 1))
            create(:membership, user: user, organisation: south, role: role, active: true)
          end
        end
      end
    end

    it 'answers 25 people by default with the total, and the rest on the next page' do
      pat = token_for(author)
      each_request([1, 2]) do |page|
        recipients(south, pat, page: page)
        expect(meta).to eq('page' => page, 'per_page' => 25, 'total' => 32)
        if page == 1
          expect(names.size).to eq(25)
          expect(names.first(3)).to eq(['Ben Dritter', 'Lea Leserin', 'Person 01'])
          expect(names.last).to eq('Person 23')
        else
          expect(names).to eq((24..30).map { |number| "Person #{number}" })
        end
      end
    end

    it 'takes per_page up to 100, and pages by it' do
      pat = token_for(author)
      each_request([{ per_page: 100 }, { per_page: 5, page: 2 }]) do |query|
        recipients(south, pat, **query)
        expected = query[:per_page] == 100 ? 32 : 5
        expect(names.size).to eq(expected)
      end
      expect(names).to eq(%w[04 05 06 07 08].map { |number| "Person #{number}" })
    end

    it 'answers a page past the end empty, with the total' do
      recipients(south, token_for(author), page: 9)

      expect(response).to have_http_status(:ok)
      expect(data).to eq([])
      expect(meta).to eq('page' => 9, 'per_page' => 25, 'total' => 32)
    end

    it 'counts the narrowed people across the pages' do
      recipients(south, token_for(author), q: 'person 0', per_page: 5)

      expect(names).to eq(%w[01 02 03 04 05].map { |number| "Person #{number}" })
      expect(meta).to eq('page' => 1, 'per_page' => 5, 'total' => 9)
    end
  end

  describe 'values the list cannot take' do
    def refused_with(message)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq('error' => 'invalid_input', 'code' => 'invalid_input', 'message' => message)
    end

    # The wording of people.list for the same value, in the same request's language.
    def people_list_says(query)
      get "/api/v1/organisations/#{north.id}/people", params: query, headers: bearer(token_for(author))
      response.parsed_body.fetch('message')
    end

    it 'refuses a page or per_page it cannot read with 422 and the wording of people.list, and cuts nothing' do
      pat = token_for(author)
      each_request([{ page: 0 }, { page: 'zwei' }, { page: '1.5' }, { page: 100_001 }, { per_page: 0 },
                    { per_page: 101 }, { per_page: 'viele' }]) do |query|
        wording = people_list_says(query)
        recipients(north, pat, **query)
        refused_with(wording)
      end
      # The counterpart: the bounds themselves are taken.
      each_request([{ page: 100_000 }, { per_page: 100 }, { per_page: 1 }]) do |query|
        recipients(north, pat, **query)
        expect(response).to have_http_status(:ok)
      end
    end

    it 'refuses a q that is no text, holds a NUL or is longer than 200 characters, with the wording of the notifications search' do
      pat = token_for(author)
      words = ->(key, **values) { I18n.t("services.notifications.inbox_query.#{key}", **values) }

      recipients(north, pat, q: %w[Ada Ben])
      refused_with(words.call(:search_not_text))
      recipients(north, pat, q: "Ad\x00a")
      refused_with(words.call(:search_nul))
      recipients(north, pat, q: 'a' * 201)
      refused_with(words.call(:search_too_long, max: 200))
      # The counterpart: 200 characters, also with blanks around them, are a search.
      recipients(north, pat, q: "  #{'a' * 200}  ")
      expect(response).to have_http_status(:ok)
      expect(meta['total']).to eq(0)
    end
  end

  describe 'who is answered' do
    it 'answers 404 where conversations are off, with the one body' do
      recipients(quiet, token_for)

      expect_not_found
      # The counterpart: the same person in an organisation where they are on.
      recipients(north, token_for)
      expect(response).to have_http_status(:ok)
    end

    it 'answers 404 for an organisation the token does not reach, and for a token limited to one project there' do
      each_request([token_for(organisations: [south]), token_for(project_scopes: { north => [project_a] })]) do |pat|
        recipients(north, pat)
        expect_not_found
      end
      # The counterpart: a token that reaches every project of it.
      recipients(north, token_for(organisations: [north]))
      expect(response).to have_http_status(:ok)
    end

    it 'answers 404 for an organisation the owner is no active member of, an unknown id and a malformed one' do
      elsewhere = create(:organisation, name: 'Fremdwerk Probe', conversations_enabled: true)
      deactivate!(south)

      each_request([south, elsewhere, SecureRandom.uuid, 'kein-uuid']) do |organisation|
        recipients(organisation, token_for(organisations: [north, south, quiet, elsewhere]))
        expect_not_found
      end
      # The counterpart: an organisation the owner is still an active member of.
      recipients(north, token_for)
      expect(response).to have_http_status(:ok)
    end

    it 'takes the id of the organisation in capitals and without dashes, as the doors read it' do
      recipients(north.id.delete('-').upcase, token_for(reader))

      expect(response).to have_http_status(:ok)
      expect(names).to eq(['Ada Autorin', 'Ben Dritter'])
    end

    it 'lets a read-only token read the list' do
      recipients(north, token_for(read_only: true))

      expect(response).to have_http_status(:ok)
      expect(names).to eq(['Ada Autorin', 'Ben Dritter'])
    end

    it 'answers 401 without a token' do
      get "/api/v1/organisations/#{north.id}/conversation_recipients"

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'the web form' do
    # The form of a new conversation asks Conversations::Recipients without a search
    # (Organisations::ConversationsController#prepare_form). The list of a token is the
    # form's: the same people in the same order.
    it 'offers the same people in the same order as the list of a token' do
      sign_in author
      get new_organisation_conversation_path(north)
      expect(response).to have_http_status(:ok)
      form = people_field_offered(Nokogiri::HTML(response.body))

      recipients(north, token_for(author), per_page: 100)

      expect(form).to eq([other_side, third, external, reader, partner].map(&:id))
      expect(data.pluck('id')).to eq(form)
    end
  end
end
