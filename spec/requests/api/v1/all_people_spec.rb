# frozen_string_literal: true

require 'rails_helper'

# What: GET /api/v1/people and GET /api/v1/people/:id (API 1.19), the people above the
#   organisations for a client that holds a token: the list of the web page /people and the
#   card of one person, read through People::AcrossOrganisations and People::MergedCard.
# Why: the door crosses organisations and shows the merges of the token's owner. So it must
#   answer only for an organisation the token reaches with every project, where its owner is
#   an active member with the people right, and leave every other one out of every row,
#   source, number and name; show a merge to its owner alone; answer one 404 for everything
#   it does not show (never a 403); keep contact details and notes out of a row and the
#   fields of the web's actions out of every answer; and answer as the web reads for the
#   same person.
RSpec.describe 'API V1 people above the organisations', :ci_guard, type: :request do
  include AllPeopleHelpers

  let(:alpha) { create(:organisation, name: 'Alpha Beispiel GmbH') }
  let(:beta) { create(:organisation, name: 'Beta Muster AG') }
  # The owner is an active member without the people right.
  let(:gamma) { create(:organisation, name: 'Gamma Probe KG') }
  # The owner's membership is deactivated.
  let(:delta) { create(:organisation, name: 'Delta Versuch eG') }
  # The owner is no member.
  let(:foreign) { create(:organisation, name: 'Fremd Firma SE') }

  let(:viewer) { create(:user, first_name: 'Vera', last_name: 'Viewer', email: 'vera@example.com') }
  let(:mara) do
    create(:user, first_name: 'Mara', last_name: 'Mitglied', email: 'mara.login@example.com',
                  email_visibility: 'contact', contact_email: 'mara@example.org')
  end
  let(:other) { create(:user, first_name: 'Otto', last_name: 'Other', email: 'otto@example.com') }

  let(:alpha_project) { ActsAsTenant.with_tenant(alpha) { create(:project, organisation: alpha) } }
  let(:beta_project) { ActsAsTenant.with_tenant(beta) { create(:project, organisation: beta) } }

  let(:not_found) { { 'error' => 'not_found', 'code' => 'not_found' } }

  attr_reader :mara_row, :kai_alpha, :kai_beta, :nora, :bert, :gerd, :dora, :fiona

  before do
    Prosopite.pause do
      join_organisation(viewer, alpha, admin: true)
      join_organisation(viewer, beta, admin: true)
      join_organisation(viewer, gamma)
      join_organisation(viewer, delta, admin: true, active: false)
      join_organisation(mara, alpha)
      join_organisation(mara, beta)
      join_organisation(other, alpha, rights: ['view_people'])
      join_organisation(other, beta, rights: ['view_people'])
      @mara_row = person_in(alpha, user: mara, name: 'Mara Mitglied', function: 'Einkauf', phone: '+49 30 5550100',
                                   notes: 'Nur dienstags im Haus.')
      @kai_alpha = person_in(alpha, name: 'Kai Kontakt', function: 'Vertrieb', email: 'kai@example.com')
      @kai_beta = person_in(beta, name: 'Kai Kontakt', company: 'Muster Handel', phone: '+49 40 5550200')
      @nora = person_in(alpha, name: 'Nora Nord', function: 'Leitung IT', email: 'nora@example.com',
                               phone: '+49 30 5550199', notes: 'Bitte nicht vor zehn anrufen.',
                               additional_details: [{ 'kind' => 'address', 'label' => 'Lager', 'value' => 'Kiefernweg 3' },
                                                    { 'kind' => 'phone', 'label' => '', 'value' => '+49 170 5550111' }])
      @bert = person_in(beta, name: 'Bert Beta', function: 'Buchhaltung')
      @gerd = person_in(gamma, name: 'Gerd Gamma')
      @dora = person_in(delta, name: 'Dora Delta')
      @fiona = person_in(foreign, name: 'Fiona Fremd')
      merge_as(viewer, [alpha, "person:#{kai_alpha.id}"], [beta, "person:#{kai_beta.id}"])
      merge_as(other, [alpha, "person:#{nora.id}"], [beta, "person:#{bert.id}"])
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def merge_as(user, *sources)
    result = Actors::MergePeople.call(entries: sources.map { |organisation, id| { org: organisation.id, id: id } },
                                      current_user: User.find(user.id))
    expect(result).to be_success
  end

  def token(organisations: [], project_scopes: {}, all_organisations: false, read_only: true, owner: viewer)
    build(:personal_access_token, user: owner, organisations: organisations, project_scopes: project_scopes,
                                  all_organisations: all_organisations, read_only: read_only).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  let(:everywhere) { token(all_organisations: true) }

  # Prosopite takes the same statement from the same line of an example twice for an N+1,
  # also when two requests read it. A request repeated in a loop runs paused; a request
  # on a line of its own stays watched.
  def list(with: everywhere, **query)
    get '/api/v1/people', params: query, headers: { 'Authorization' => "Bearer #{with.token}" }
    response
  end

  def card(id, with: everywhere)
    get "/api/v1/people/#{id}", headers: { 'Authorization' => "Bearer #{with.token}" }
    response
  end

  def address(organisation, entry)
    "#{organisation.id}:#{entry}"
  end

  def names(answer)
    answer.parsed_body['data'].pluck('name')
  end

  def organisations_of(row)
    row['sources'].map { |source| source.dig('organisation', 'name') }
  end

  def rows(answer)
    answer.parsed_body['data'].map { |row| [row['name'], organisations_of(row)] }
  end

  def named_organisations(answer)
    answer.parsed_body.dig('meta', 'organisations').pluck('name')
  end

  # Every key of a JSON value, at any depth.
  def keys_of(value)
    case value
    when Hash then value.keys + value.values.flat_map { |inner| keys_of(inner) }
    when Array then value.flat_map { |inner| keys_of(inner) }
    else []
    end
  end

  def all_rows
    [['Bert Beta', ['Beta Muster AG']], ['Kai Kontakt', ['Alpha Beispiel GmbH', 'Beta Muster AG']],
     ['Mara Mitglied', ['Alpha Beispiel GmbH', 'Beta Muster AG']], ['Nora Nord', ['Alpha Beispiel GmbH']],
     ['Otto Other', ['Alpha Beispiel GmbH', 'Beta Muster AG']], ['Vera Viewer', ['Alpha Beispiel GmbH', 'Beta Muster AG']]]
  end

  def left_out
    ['Gamma Probe KG', gamma.id, 'Gerd Gamma', 'Delta Versuch eG', delta.id, 'Dora Delta', 'Fremd Firma SE',
     foreign.id, 'Fiona Fremd']
  end

  describe 'who is answered' do
    it 'lists the people of every organisation where the owner is an active member with the people right' do
      answer = list

      expect(answer).to have_http_status(:ok)
      expect(rows(answer)).to eq(all_rows)
      expect(answer.parsed_body['meta']).to eq(
        'page' => 1, 'per_page' => 50, 'total' => 6,
        'organisations' => [{ 'id' => alpha.id, 'name' => 'Alpha Beispiel GmbH' }, { 'id' => beta.id, 'name' => 'Beta Muster AG' }]
      )
      left_out.each { |word| expect(answer.body).not_to include(word), word }
    end

    it "lists only A's people with a token for A, each with the one source A" do
      answer = list(with: token(organisations: [alpha]))

      expect(rows(answer)).to eq([['Kai Kontakt', ['Alpha Beispiel GmbH']], ['Mara Mitglied', ['Alpha Beispiel GmbH']],
                                  ['Nora Nord', ['Alpha Beispiel GmbH']], ['Otto Other', ['Alpha Beispiel GmbH']],
                                  ['Vera Viewer', ['Alpha Beispiel GmbH']]])
      expect(answer.parsed_body.dig('meta', 'total')).to eq(5)
      expect(named_organisations(answer)).to eq(['Alpha Beispiel GmbH'])
      ['Beta Muster AG', beta.id, 'Bert Beta', kai_beta.id].each { |word| expect(answer.body).not_to include(word), word }
      expect(names(list)).to include('Bert Beta')
    end

    it 'gives a token limited to some projects of A nothing of A' do
      answer = list(with: token(organisations: [alpha], project_scopes: { alpha => [alpha_project] }))

      expect(answer).to have_http_status(:ok)
      expect(answer.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 50, 'total' => 0, 'organisations' => [] })
      expect(list(with: token(organisations: [alpha])).parsed_body.dig('meta', 'total')).to eq(5)
    end

    it 'leaves out the organisation a token reaches with some projects beside one it reaches whole' do
      answer = list(with: token(organisations: [alpha, beta], project_scopes: { beta => [beta_project] }))

      expect(named_organisations(answer)).to eq(['Alpha Beispiel GmbH'])
      expect(answer.parsed_body['data'].flat_map { |row| organisations_of(row) }.uniq).to eq(['Alpha Beispiel GmbH'])
      expect(named_organisations(list(with: token(organisations: [alpha, beta])))).to eq(['Alpha Beispiel GmbH', 'Beta Muster AG'])
    end

    it 'leaves out an organisation where the membership is deactivated' do
      pat = token(all_organisations: true)
      expect(named_organisations(list(with: pat))).to eq(['Alpha Beispiel GmbH', 'Beta Muster AG'])
      expect(list(with: pat).body).not_to include('Dora Delta')

      Membership.find_by!(user: viewer, organisation: delta).update!(active: true)

      expect(named_organisations(list(with: pat))).to eq(['Alpha Beispiel GmbH', 'Beta Muster AG', 'Delta Versuch eG'])
      expect(names(list(with: pat))).to include('Dora Delta')
    end

    it 'leaves out an organisation where the owner lacks the people right' do
      expect(names(list)).not_to include('Gerd Gamma')

      ActsAsTenant.with_tenant(gamma) do
        role = create(:role, organisation: gamma, title: Role::ACCOUNT_ADMIN_TITLE)
        Membership.find_by!(user: viewer, organisation: gamma).update!(role: role)
      end

      expect(names(list)).to include('Gerd Gamma')
      expect(named_organisations(list)).to include('Gamma Probe KG')
    end

    it 'answers 200 with no row, no number and no organisation when none contributes' do
      pat = token(organisations: [gamma])
      answer = list(with: pat)

      expect(answer).to have_http_status(:ok)
      expect(answer.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 50, 'total' => 0, 'organisations' => [] })

      ActsAsTenant.with_tenant(gamma) do
        role = create(:role, organisation: gamma, title: Role::ACCOUNT_ADMIN_TITLE)
        Membership.find_by!(user: viewer, organisation: gamma).update!(role: role)
      end
      expect(names(list(with: pat))).to eq(['Gerd Gamma', 'Vera Viewer'])
    end
  end

  # The answers above are right also for a read that loads every organisation of the
  # owner and drops most of them afterwards. This pins the read itself: the organisations
  # are narrowed to the reach of the token where they are found
  # (Organisation.reached_with_every_project), so nothing of another one is loaded or read.
  describe 'a token that reaches A with every project, B with one project and C not at all' do
    let!(:pat) { token(organisations: [alpha, beta], project_scopes: { beta => [beta_project] }) }

    # The owner holds the people right in all three: gamma becomes C, an organisation
    # the owner could read and the token does not name.
    before do
      ActsAsTenant.with_tenant(gamma) do
        role = create(:role, organisation: gamma, title: Role::ACCOUNT_ADMIN_TITLE)
        Membership.find_by!(user: viewer, organisation: gamma).update!(role: role)
      end
    end

    # The Organisation records a request loaded and the organisations whose people
    # directory it built.
    def observed(&request)
      loaded = nil
      built = organisation_ids_of_directories_built { loaded = organisation_ids_loaded(&request) }
      [loaded.uniq, built.uniq]
    end

    it 'lists the people of A alone, and loads and reads only that organisation' do
      loaded, built = observed { list(with: pat) }

      expect(response).to have_http_status(:ok)
      expect(named_organisations(response)).to eq(['Alpha Beispiel GmbH'])
      expect(names(response)).to eq(['Kai Kontakt', 'Mara Mitglied', 'Nora Nord', 'Otto Other', 'Vera Viewer'])
      expect(response.parsed_body['data'].flat_map { |row| organisations_of(row) }.uniq).to eq(['Alpha Beispiel GmbH'])
      ['Beta Muster AG', beta.id, 'Bert Beta', 'Gamma Probe KG', gamma.id, 'Gerd Gamma'].each do |word|
        expect(response.body).not_to include(word), word
      end
      expect([loaded, built]).to eq([[alpha.id], [alpha.id]])
    end

    it 'reads all three for a token of the whole account (the counterpart)' do
      loaded, built = observed { list }

      expect(named_organisations(response)).to eq(['Alpha Beispiel GmbH', 'Beta Muster AG', 'Gamma Probe KG'])
      expect([loaded, built]).to eq([[alpha.id, beta.id, gamma.id], [alpha.id, beta.id, gamma.id]])
    end

    it 'narrows to an organisation inside the reach: B and C are the 404, and nothing of them is loaded or read' do
      Prosopite.pause do
        [beta.id, gamma.id].each do |id|
          loaded, built = observed { list(with: pat, organisation_id: id) }

          expect(response).to have_http_status(:not_found)
          expect(response.parsed_body).to eq(not_found)
          expect([loaded, built]).to eq([[alpha.id], [alpha.id]]), id
        end
      end
      expect(named_organisations(list(with: pat, organisation_id: alpha.id))).to eq(['Alpha Beispiel GmbH'])
    end

    it 'opens a card in A, and answers 404 for an address in B or C without reading their directory' do
      loaded, built = observed { card(address(alpha, "person:#{nora.id}"), with: pat) }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig('data', 'name')).to eq('Nora Nord')
      expect([loaded, built]).to eq([[alpha.id], [alpha.id]])

      Prosopite.pause do
        [address(beta, "person:#{bert.id}"), address(gamma, "person:#{gerd.id}")].each do |id|
          loaded, built = observed { card(id, with: pat) }

          expect(response).to have_http_status(:not_found)
          expect(response.parsed_body).to eq(not_found)
          expect([loaded, built]).to eq([[alpha.id], [alpha.id]]), id
        end
        # The counterpart: a token of the whole account opens both.
        expect(card(address(beta, "person:#{bert.id}")).parsed_body.dig('data', 'name')).to eq('Bert Beta')
        expect(card(address(gamma, "person:#{gerd.id}")).parsed_body.dig('data', 'name')).to eq('Gerd Gamma')
      end
    end

    it 'shows the merged person with the one source A, and reads no directory of B for it' do
      loaded, built = observed { card(address(alpha, "person:#{kai_alpha.id}"), with: pat) }

      expect(response.parsed_body.dig('data', 'sources').map { |source| source.dig('organisation', 'name') })
        .to eq(['Alpha Beispiel GmbH'])
      expect([loaded, built]).to eq([[alpha.id], [alpha.id]])
    end

    it 'loads and reads nothing for a token that reaches no organisation with every project' do
      limited = token(organisations: [beta], project_scopes: { beta => [beta_project] })

      loaded, built = observed { list(with: limited) }
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 50, 'total' => 0, 'organisations' => [] })
      expect([loaded, built]).to eq([[], []])

      loaded, built = observed { card(address(beta, "person:#{bert.id}"), with: limited) }
      expect(response).to have_http_status(:not_found)
      expect([loaded, built]).to eq([[], []])
    end

    it 'leaves out A once the membership there is deactivated, and then loads and reads nothing' do
      Membership.find_by!(user: viewer, organisation: alpha).update!(active: false)

      loaded, built = observed { list(with: pat) }

      expect(response.parsed_body.dig('meta', 'organisations')).to eq([])
      expect([loaded, built]).to eq([[], []])
    end
  end

  describe 'merges' do
    it "shows the owner's merge over A and B as one row with two sources, and as one card" do
      kai = list.parsed_body['data'].select { |row| row['name'] == 'Kai Kontakt' }

      expect(kai.map { |row| organisations_of(row) }).to eq([['Alpha Beispiel GmbH', 'Beta Muster AG']])
      expect(kai.first['sources'].pluck('id')).to eq(["person:#{kai_alpha.id}", "person:#{kai_beta.id}"])
      expect(card(address(alpha, "person:#{kai_alpha.id}")).parsed_body.dig('data', 'sources').pluck('id'))
        .to eq(["person:#{kai_alpha.id}", "person:#{kai_beta.id}"])
    end

    it 'makes two members with the same account one row' do
      mara_rows = list.parsed_body['data'].select { |row| row['name'] == 'Mara Mitglied' }

      expect(mara_rows.size).to eq(1)
      expect(mara_rows.first['sources'].map { |source| [source['id'], source['kind']] })
        .to eq([["member:#{mara.id}", 'member'], ["member:#{mara.id}", 'member']])
    end

    it 'changes nothing for the owner by a merge another account made over the same rows' do
      expect(rows(list)).to include(['Bert Beta', ['Beta Muster AG']], ['Nora Nord', ['Alpha Beispiel GmbH']])
      expect(card(address(alpha, "person:#{nora.id}")).parsed_body.dig('data', 'sources').size).to eq(1)

      theirs = list(with: token(all_organisations: true, owner: other))
      expect(rows(theirs)).to include(['Nora Nord', ['Alpha Beispiel GmbH', 'Beta Muster AG']])
      expect(names(theirs)).not_to include('Bert Beta')
    end

    it 'shows the merged person as one row with the one source A to a token for A only' do
      kai = list(with: token(organisations: [alpha])).parsed_body['data'].select { |row| row['name'] == 'Kai Kontakt' }

      expect(kai.map { |row| organisations_of(row) }).to eq([['Alpha Beispiel GmbH']])
      expect(kai.first['id']).to eq(address(alpha, "person:#{kai_alpha.id}"))
    end

    it 'answers the same people in the same order with the same total as the read of the web page' do
      web = People::AcrossOrganisations.call(viewer: User.find(viewer.id))
      answer = list

      expect(answer.parsed_body['data'].pluck('id'))
        .to eq(web.rows.map { |row| People::MergedCard.address_of(row.sources.first.organisation_id, row.sources.first.fields[:id]) })
      expect(names(answer)).to eq(web.rows.map(&:name))
      expect(answer.parsed_body.dig('meta', 'total')).to eq(web.total)
      expect(answer.parsed_body.dig('meta', 'organisations')).to eq(web.organisations.map(&:stringify_keys))
    end
  end

  describe 'parameters' do
    it 'finds a person by a value the row does not show, and answers no match with an empty list' do
      expect(names(list(q: 'nora@example.com'))).to eq(['Nora Nord'])
      expect(names(list(q: 'Kiefernweg'))).to eq(['Nora Nord'])

      none = list(q: 'kein Treffer hier')
      expect(none).to have_http_status(:ok)
      expect(none.parsed_body['data']).to eq([])
      expect(none.parsed_body.dig('meta', 'total')).to eq(0)
    end

    it 'redacts the search term in both request log representations' do
      answer = list(q: 'nora@example.com', per_page: 1)

      expect(names(answer)).to eq(['Nora Nord'])
      expect(request.filtered_parameters).to include('q' => '[FILTERED]', 'per_page' => '1')
      expect(request.filtered_path).to include('q=[FILTERED]', 'per_page=1')
      expect(request.filtered_path).not_to include('nora')
    end

    it 'also redacts the raw request path for encoded and bracketed search parameters' do
      headers = { 'Authorization' => "Bearer #{everywhere.token}" }
      { '%71' => :ok, 'q%5B%5D' => :bad_request }.each do |key, status|
        get "/api/v1/people?#{key}=nora%40example.com", headers: headers

        expect(response).to have_http_status(status)
        expect(request.filtered_path).to include("#{key}=[FILTERED]")
        expect(request.filtered_parameters.fetch('q')).to eq('[FILTERED]')
      end
    end

    it 'redacts a whole search containing semicolons and keeps the neighbouring paging parameters' do
      get '/api/v1/people?page=1&q=Office;Building=B;Floor=2&per_page=10',
          headers: { 'Authorization' => "Bearer #{everywhere.token}" }

      expect(response).to have_http_status(:ok)
      expect(request.query_parameters.fetch('q')).to eq('Office;Building=B;Floor=2')
      expect(request.filtered_path).to eq('/api/v1/people?page=1&q=[FILTERED]&per_page=10')
    end

    it 'narrows to one contributing organisation, and the row then shows only its source' do
      answer = list(organisation_id: beta.id)

      expect(rows(answer)).to eq([['Bert Beta', ['Beta Muster AG']], ['Kai Kontakt', ['Beta Muster AG']],
                                  ['Mara Mitglied', ['Beta Muster AG']], ['Otto Other', ['Beta Muster AG']],
                                  ['Vera Viewer', ['Beta Muster AG']]])
      expect(answer.parsed_body.dig('meta', 'total')).to eq(5)
      expect(list(organisation_id: '').parsed_body.dig('meta', 'total')).to eq(6)
    end

    it 'answers one 404 for every organisation that does not contribute' do
      alpha_only = token(organisations: [alpha])
      some_projects = token(organisations: [alpha, beta], project_scopes: { beta => [beta_project] })
      refused = Prosopite.pause do
        [[everywhere, SecureRandom.uuid], [everywhere, foreign.id], [alpha_only, beta.id], [some_projects, beta.id],
         [everywhere, delta.id], [everywhere, gamma.id], [everywhere, 'oops'], [everywhere, [alpha.id]]].map do |pat, id|
          answer = list(with: pat, organisation_id: id)
          [answer.status, answer.parsed_body]
        end
      end

      expect(refused).to all(eq([404, not_found]))
      expect(list(with: alpha_only, organisation_id: alpha.id)).to have_http_status(:ok)
      expect(list(with: some_projects, organisation_id: alpha.id)).to have_http_status(:ok)
    end

    # A page beyond the end is empty, as at the door of one organisation: a client that
    # pages until no rows come back stops. Held at the last page (the web's rule), that
    # client read the last page again and again.
    it 'pages by 50 by default and by per_page up to 100, and answers a page beyond the end with no rows' do
      Prosopite.pause { (1..50).each { |number| person_in(alpha, name: format('Anton Beispiel %02d', number)) } }

      first = list
      expect(first.parsed_body['data'].size).to eq(50)
      expect(first.parsed_body['meta'].slice('page', 'per_page', 'total')).to eq('page' => 1, 'per_page' => 50, 'total' => 56)
      expect(names(list(page: 2))).to eq(['Bert Beta', 'Kai Kontakt', 'Mara Mitglied', 'Nora Nord', 'Otto Other', 'Vera Viewer'])

      last = list(page: 3, per_page: 20)
      expect(last.parsed_body['meta'].slice('page', 'per_page', 'total')).to eq('page' => 3, 'per_page' => 20, 'total' => 56)
      expect(last.parsed_body['data'].size).to eq(16)
      beyond = list(page: 4, per_page: 20)
      expect(beyond.parsed_body['meta'].slice('page', 'per_page', 'total')).to eq('page' => 4, 'per_page' => 20, 'total' => 56)
      expect(beyond.parsed_body['data']).to eq([])
      expect(list(per_page: 100).parsed_body['data'].size).to eq(56)
      far = list(page: 100_000)
      expect([far.parsed_body.dig('meta', 'page'), far.parsed_body['data']]).to eq([100_000, []])
    end

    it 'answers the first page of a search without match as page 1' do
      expect(list(q: 'kein Treffer hier').parsed_body['meta'].slice('page', 'total')).to eq('page' => 1, 'total' => 0)
    end

    it 'refuses a page or a page size outside its bounds with 400, never cutting it' do
      refused = Prosopite.pause do
        [{ per_page: 101 }, { per_page: 0 }, { per_page: 'abc' }, { page: 0 }, { page: 100_001 }, { page: '1.5' },
         { per_page: ['10'] }].map { |query| [query, list(**query)] }
      end

      refused.each do |query, answer|
        expect(answer).to have_http_status(:bad_request), query.inspect
        expect(answer.parsed_body.slice('error', 'code')).to eq('error' => 'bad_request', 'code' => 'invalid_input')
        expect(answer.parsed_body['message']).to be_present
      end
      expect(list(per_page: 100, page: 1)).to have_http_status(:ok)
    end

    it 'refuses a search that is no text with 400, in the language of the token owner' do
      [{ q: ['Nora'] }, { q: { 'name' => 'Nora' } }].each do |query|
        answer = list(**query)

        expect(answer).to have_http_status(:bad_request)
        expect(answer.parsed_body).to eq('error' => 'bad_request', 'code' => 'invalid_input',
                                         'message' => I18n.t('services.all_people_api.search_not_text', locale: I18n.default_locale))
      end
      viewer.update!(language_preference: 'en')
      expect(list(q: ['Nora']).parsed_body['message']).to eq(I18n.t('services.all_people_api.search_not_text', locale: :en))
      expect(list(q: 'Nora')).to have_http_status(:ok)
    end
  end

  describe 'fields' do
    let(:last_meeting_at) { 2.days.ago }
    let(:row_keys) { %w[id name picture kind function department company last_contact lead_organisation_id sources] }
    let(:card_keys) { %w[id name picture kind lead_organisation_id fields sources last_contact] }

    before do
      Prosopite.pause do
        meeting_in(alpha, at: 5.days.ago, person: kai_alpha)
        meeting_in(beta, at: last_meeting_at, person: kai_beta)
      end
    end

    it 'gives a row and a card exactly the keys of the contract' do
      answer = list

      answer.parsed_body['data'].each do |row|
        expect(row.keys).to eq(row_keys)
        row['sources'].each { |source| expect(source.keys).to eq(%w[id kind organisation]) }
      end
      kai = card(address(alpha, "person:#{kai_alpha.id}")).parsed_body['data']
      expect(kai.keys).to eq(card_keys)
      expect(kai['sources'].map(&:keys)).to all(eq(%w[id kind name notes organisation]))
      expect(kai['fields'].map(&:keys)).to all(eq(%w[key label differs values]))
      expect(kai['fields'].flat_map { |field| field['values'] }.map(&:keys)).to all(eq(%w[text kind organisation_ids]))
      expect(kai['last_contact'].keys).to eq(%w[on kind organisation])
      expect(answer.parsed_body['data'].find { |row| row['name'] == 'Kai Kontakt' }['last_contact'].keys).to eq(%w[on kind])
    end

    it "names the picture of a member's account on the row and the card, none for a contact (API 1.27.0)" do
      give_picture(mara)

      rows = list.parsed_body['data']

      expect_picture_of(rows.find { |row| row['name'] == 'Mara Mitglied' }['picture'], mara)
      expect(rows.find { |row| row['name'] == 'Kai Kontakt' }['picture']).to be_nil
      expect_picture_of(card(address(beta, "member:#{mara.id}")).parsed_body.dig('data', 'picture'), mara)
      expect(card(address(alpha, "person:#{kai_alpha.id}")).parsed_body.dig('data', 'picture')).to be_nil
    end

    it 'carries no email, phone number or note in a row, of a member or of a contact' do
      body = list.body

      ['nora@example.com', '+49 30 5550199', 'Bitte nicht vor zehn anrufen.', 'Kiefernweg 3', 'mara@example.org',
       'mara.login@example.com', '+49 30 5550100', 'Nur dienstags im Haus.', 'kai@example.com'].each do |value|
        expect(body).not_to include(value), value
      end
      expect(card(address(alpha, "person:#{nora.id}")).body).to include('nora@example.com', 'Bitte nicht vor zehn anrufen.')
      expect(card(address(alpha, "member:#{mara.id}")).body).to include('mara@example.org', 'Nur dienstags im Haus.')
    end

    it 'hands out no merge and no field of the web actions in any answer, and the picture only as picture' do
      answers = [list,
                 list(organisation_id: alpha.id),
                 card(address(alpha, "person:#{kai_alpha.id}")),
                 card(address(beta, "member:#{mara.id}")),
                 card(address(alpha, "person:#{nora.id}"))]
      keys = answers.flat_map { |answer| keys_of(answer.parsed_body) }.uniq

      expect(keys & %w[merge_id holdings lane edit takeover detachable avatar avatar_user avatar_url
                       person_id member_id value_count]).to be_empty
      expect(keys.grep(/merge|avatar/)).to be_empty
      expect(keys).to include('lead_organisation_id', 'organisation_ids', 'notes')
    end

    it "gives a member's email as the member shows it, never the address they sign in with" do
      mara_card = card(address(beta, "member:#{mara.id}"))

      email = mara_card.parsed_body.dig('data', 'fields').find { |field| field['key'] == 'email' }
      expect(email['values'].pluck('text')).to eq(['mara@example.org'])
      expect(mara_card.body).not_to include('mara.login@example.com')

      mara.update!(email_visibility: 'none')
      fields = card(address(beta, "member:#{mara.id}")).parsed_body.dig('data', 'fields')
      expect(fields.pluck('key')).not_to include('email')
    end

    it 'names a lead organisation and the organisation of the last contact among the sources of the same answer' do
      kai_row = list.parsed_body['data'].find { |row| row['name'] == 'Kai Kontakt' }
      kai = card(address(alpha, "person:#{kai_alpha.id}")).parsed_body['data']

      expect(kai_row['lead_organisation_id']).to eq(beta.id)
      expect(kai_row['sources'].map { |source| source.dig('organisation', 'id') }).to include(kai_row['lead_organisation_id'])
      expect(kai_row['last_contact']).to eq('on' => last_meeting_at.to_date.iso8601, 'kind' => 'meeting')
      expect(kai['lead_organisation_id']).to eq(beta.id)
      expect(kai['last_contact']).to eq('on' => last_meeting_at.to_date.iso8601, 'kind' => 'meeting',
                                        'organisation' => { 'id' => beta.id, 'name' => 'Beta Muster AG' })
      named = kai['sources'].map { |source| source.dig('organisation', 'id') }
      expect(named).to include(kai['lead_organisation_id'], kai.dig('last_contact', 'organisation', 'id'))
    end

    it 'uses the later event on the same day for the last contact and to break a lead tie' do
      day = 2.days.ago.beginning_of_day
      meeting_in(alpha, at: day + 9.hours, user: other)
      ActsAsTenant.with_tenant(beta) do
        ticket = create(:ticket, organisation: beta, project: beta_project)
        create(:activity, :updated, organisation: beta, trackable: ticket, actor: other, created_at: day + 17.hours)
      end

      row = list(q: other.full_name).parsed_body.fetch('data').sole
      detail = card(row.fetch('id')).parsed_body.fetch('data')
      last = { 'on' => day.to_date.iso8601, 'kind' => 'ticket' }
      expect(row.fetch('last_contact')).to eq(last)
      expect(detail.fetch('last_contact')).to eq(last.merge('organisation' => { 'id' => beta.id, 'name' => beta.name }))
      expect([row, detail].pluck('lead_organisation_id')).to eq([beta.id, beta.id])
    end

    # The name of a kind is the key of that kind in every language, so the language of the
    # token's owner changes no key, no count and no lead.
    %w[de en].each do |language|
      it "counts an unlabelled detail and its explicitly labelled duplicate once in both lead rankings (#{language})" do
        viewer.update!(language_preference: language)
        person_in(alpha, user: other, name: other.full_name, function: 'Einkauf', company: nil)
        person_in(beta, user: other, name: other.full_name, function: nil, company: nil, additional_details: [
                    { 'kind' => 'phone', 'label' => '', 'value' => '12345' },
                    { 'kind' => 'phone', 'label' => 'Telefon', 'value' => '12345' }
                  ])

        row = list(q: other.full_name).parsed_body.fetch('data').sole
        detail = card(row.fetch('id')).parsed_body.fetch('data')

        expect([row, detail].pluck('lead_organisation_id')).to eq([alpha.id, alpha.id])
        expect(detail.fetch('fields').select { |field| field.fetch('key').start_with?('detail:') }.map { |field| field.fetch('key') })
          .to eq(['detail:phone'])
      end
    end

    it 'gives a card the same keys, values and lead whatever the language of the token owner' do
      person_in(alpha, user: other, name: other.full_name, function: 'Einkauf', company: nil, additional_details: [
                  { 'kind' => 'phone', 'label' => 'Phone', 'value' => '0301' },
                  { 'kind' => 'email', 'label' => ' e-mail ', 'value' => 'otto@example.org' }
                ])
      person_in(beta, user: other, name: other.full_name, function: nil, company: nil, additional_details: [
                  { 'kind' => 'phone', 'label' => '', 'value' => '0301' },
                  { 'kind' => 'phone', 'label' => 'Telefon', 'value' => '0302' },
                  { 'kind' => 'email', 'label' => '', 'value' => 'otto@example.org' }
                ])
      id = list(q: other.full_name).parsed_body.fetch('data').sole.fetch('id')

      answers = Prosopite.pause do
        %w[de en].map do |language|
          viewer.update!(language_preference: language)
          detail = card(id).parsed_body.fetch('data')
          fields = detail.fetch('fields').select { |field| field.fetch('key').start_with?('detail:') }
          [detail.fetch('lead_organisation_id'),
           fields.map { |field| [field.fetch('key'), field.fetch('differs'), field.fetch('values').map { |value| [value.fetch('text'), value.fetch('organisation_ids')] }] }]
        end
      end

      expect(answers.first).to eq([alpha.id, [['detail:phone', true, [['0301', [alpha.id, beta.id]], ['0302', [beta.id]]]],
                                              ['detail:email', false, [['otto@example.org', [alpha.id, beta.id]]]]]])
      expect(answers.last).to eq(answers.first)
    end

    {
      'phone' => ['01234', '01 234', '012 34'],
      'email' => ['info@example.com', 'Info@example.com', 'INFO@example.com']
    }.each do |kind, spellings|
      it "ranks by the distinct values displayed when another source gives a text field the #{kind} kind" do
        person_in(alpha, user: other, name: other.full_name, function: 'Einkauf', company: nil, additional_details: [
                    { 'kind' => kind, 'label' => 'Kontakt', 'value' => spellings.first }
                  ])
        person_in(beta, user: other, name: other.full_name, function: nil, company: nil, additional_details:
                  spellings.map { |value| { 'kind' => 'text', 'label' => 'kontakt', 'value' => value } })

        row = list(q: other.full_name).parsed_body.fetch('data').sole
        detail = card(row.fetch('id')).parsed_body.fetch('data')
        field = detail.fetch('fields').find { |entry| entry.fetch('key') == 'detail:kontakt' }

        expect(field.fetch('values').sole.fetch('organisation_ids')).to contain_exactly(alpha.id, beta.id)
        expect([row, detail].pluck('lead_organisation_id')).to eq([alpha.id, alpha.id])
      end
    end

    it 'gives every value of the card with the organisations that hold it, the lead first' do
      kai = card(address(alpha, "person:#{kai_alpha.id}")).parsed_body['data']

      expect(kai['fields'].map { |field| [field['key'], field['label'], field['differs']] })
        .to eq([['name', nil, false], ['function', nil, true], ['company', nil, true], ['email', nil, true], ['phone', nil, true]])
      expect(kai['fields'].find { |field| field['key'] == 'phone' }['values'])
        .to eq([{ 'text' => '+49 40 5550200', 'kind' => 'phone', 'organisation_ids' => [beta.id] }])
      expect(kai['fields'].first['values']).to eq([{ 'text' => 'Kai Kontakt', 'kind' => nil, 'organisation_ids' => [beta.id, alpha.id] }])

      nora_card = card(address(alpha, "person:#{nora.id}")).parsed_body['data']
      details = nora_card['fields'].select { |field| field['key'].start_with?('detail:') }
      expect(details.map { |field| [field['key'], field['label'], field['values'].first['kind']] })
        .to eq([['detail:lager', 'Lager', 'address'], ['detail:phone', PersonDetail.kind_name('phone'), 'phone']])
    end
  end

  describe 'the card and its identifier' do
    it 'opens member and contact cards when the entry UUID is uppercase' do
      { member: mara.id, person: nora.id }.each do |kind, id|
        answer = card(address(alpha, "#{kind}:#{id.upcase}"))

        expect(answer).to have_http_status(:ok)
        expect(answer.parsed_body.dig('data', 'id')).to eq(address(alpha, "#{kind}:#{id}"))
      end
    end

    it 'opens the same card from the address of every source, named by the address of the first source' do
      rows = list.parsed_body['data']
      [[alpha, beta, "member:#{mara.id}", "member:#{mara.id}"],
       [alpha, beta, "person:#{kai_alpha.id}", "person:#{kai_beta.id}"]].each do |first, second, first_entry, second_entry|
        one, two = Prosopite.pause { [card(address(first, first_entry)), card(address(second, second_entry))] }

        expect(one).to have_http_status(:ok)
        expect(two.parsed_body).to eq(one.parsed_body)
        expect(one.parsed_body.dig('data', 'id')).to eq(address(first, first_entry))
        expect(one.parsed_body.dig('data', 'id')).to eq(rows.find { |row| row['name'] == one.parsed_body.dig('data', 'name') }['id'])
      end
    end

    # Narrowed to one organisation, a row shows that organisation's source alone and is
    # named by it; the card is always the whole person and named by the first source of
    # all. Both addresses open that card: a client keeps the card's id as the person's.
    it 'names a narrowed row by the source it shows, and its card by the first source of the whole person' do
      narrowed = list(organisation_id: beta.id).parsed_body['data'].find { |row| row['name'] == 'Kai Kontakt' }
      whole = list.parsed_body['data'].find { |row| row['name'] == 'Kai Kontakt' }
      from_narrowed = card(narrowed['id'])
      from_whole = card(whole['id'])

      expect([narrowed['id'], narrowed['sources'].pluck('id')]).to eq([address(beta, "person:#{kai_beta.id}"), ["person:#{kai_beta.id}"]])
      expect(whole['id']).to eq(address(alpha, "person:#{kai_alpha.id}"))
      expect(from_narrowed.parsed_body.dig('data', 'id')).to eq(whole['id'])
      expect(from_narrowed.parsed_body.dig('data', 'sources').map { |source| source.dig('organisation', 'name') })
        .to eq(['Alpha Beispiel GmbH', 'Beta Muster AG'])
      expect(from_whole.parsed_body).to eq(from_narrowed.parsed_body)
    end

    it 'keeps every old address after the merge is taken apart, each showing only its own source' do
      group = PersonGroupEntry.owned_by(viewer).pick(:person_group_id)
      expect(Actors::SplitPerson.call(group_id: group, current_user: User.find(viewer.id))).to be_success

      first = card(address(alpha, "person:#{kai_alpha.id}")).parsed_body['data']
      second = card(address(beta, "person:#{kai_beta.id}")).parsed_body['data']

      expect([first['id'], first['sources'].pluck('id')]).to eq([address(alpha, "person:#{kai_alpha.id}"), ["person:#{kai_alpha.id}"]])
      expect([second['id'], second['sources'].pluck('id')]).to eq([address(beta, "person:#{kai_beta.id}"), ["person:#{kai_beta.id}"]])
      expect(rows(list)).to include(['Kai Kontakt', ['Alpha Beispiel GmbH']], ['Kai Kontakt', ['Beta Muster AG']])
    end

    it 'leaves out a source of an organisation that does not contribute, with everything it holds' do
      alpha_only = token(organisations: [alpha])
      kai = card(address(alpha, "person:#{kai_alpha.id}"), with: alpha_only)

      expect(kai.parsed_body.dig('data', 'sources').map { |source| source.dig('organisation', 'name') }).to eq(['Alpha Beispiel GmbH'])
      ['Beta Muster AG', beta.id, kai_beta.id, '+49 40 5550200', 'Muster Handel'].each { |word| expect(kai.body).not_to include(word), word }
      expect(kai.parsed_body.dig('data', 'lead_organisation_id')).to eq(alpha.id)

      expect(card(address(beta, "person:#{kai_beta.id}"), with: alpha_only).parsed_body).to eq(not_found)
      expect(card(address(beta, "person:#{bert.id}"), with: alpha_only)).to have_http_status(:not_found)
      expect(card(address(beta, "person:#{bert.id}"))).to have_http_status(:ok)
    end

    it 'opens a contact with a scoped token without looking up possible takeover targets' do
      expect(Actors::TakeOverPerson).not_to receive(:target_ids_for)

      answer = card(address(alpha, "person:#{nora.id}"), with: token(organisations: [alpha]))
      expect(answer).to have_http_status(:ok)
      expect(answer.parsed_body.dig('data', 'name')).to eq('Nora Nord')
    end

    it 'answers an unknown, foreign, invisible or misshapen address with the 404 of a missing one' do
      addresses = [address(alpha, "person:#{SecureRandom.uuid}"), address(foreign, "person:#{fiona.id}"),
                   address(gamma, "person:#{gerd.id}"), address(delta, "person:#{dora.id}"), 'oops', alpha.id,
                   "#{alpha.id}:", address(alpha, "ticket:#{nora.id}"), address(alpha, 'person:oops'), "x:person:#{nora.id}",
                   address(alpha, "person:#{bert.id}"), address(alpha, "person:#{nora.id}.junk"),
                   address(alpha, "person:#{nora.id}.extra.suffix")]
      answers = Prosopite.pause { addresses.map { |id| [card(id).status, card(id).parsed_body] } }

      expect(answers).to all(eq([404, not_found]))
      expect(card(address(alpha, "person:#{nora.id}"))).to have_http_status(:ok)
    end

    it 'gives the notes per source, null where a source has none' do
      sources = card(address(alpha, "member:#{mara.id}")).parsed_body.dig('data', 'sources')

      expect(sources.map { |source| [source.dig('organisation', 'name'), source['notes']] })
        .to eq([['Alpha Beispiel GmbH', 'Nur dienstags im Haus.'], ['Beta Muster AG', nil]])
    end
  end

  describe 'tokens' do
    it 'lets a read-only token read both, as any token' do
      [token(all_organisations: true, read_only: true), token(all_organisations: true, read_only: false)].each do |pat|
        answers = Prosopite.pause { [list(with: pat).status, card(address(alpha, "person:#{nora.id}"), with: pat).status] }
        expect(answers).to eq([200, 200])
      end
    end

    it 'answers 401 without a token and to a revoked one' do
      pat = token(all_organisations: true)
      expect(list(with: pat)).to have_http_status(:ok)

      get '/api/v1/people'
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to eq('error' => 'unauthorized', 'code' => 'unauthorized')
      get "/api/v1/people/#{address(alpha, "person:#{nora.id}")}"
      expect(response).to have_http_status(:unauthorized)

      pat.revoke!
      expect(list(with: pat)).to have_http_status(:unauthorized)
      expect(card(address(alpha, "person:#{nora.id}"), with: pat)).to have_http_status(:unauthorized)
    end

    it 'has no route that writes under /api/v1/people' do
      verbs = Rails.application.routes.routes.filter_map do |route|
        path = route.path.spec.to_s
        [route.verb, path.delete_suffix('(.:format)')] if path.start_with?('/api/v1/people')
      end

      expect(verbs).to contain_exactly(['GET', '/api/v1/people'], ['GET', '/api/v1/people/:id'])
    end
  end
end
