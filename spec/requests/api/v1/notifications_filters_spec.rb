# frozen_string_literal: true

require 'rails_helper'

# What:  GET /api/v1/notifications with the filters of API 1.17.0 (capability
#        notifications.filters): organisation_ids[], kinds[] and q. They narrow
#        the rows and all three counters after the rights, and an empty choice
#        narrows nothing. Unusable values answer 400, an organisation the token
#        or the person cannot reach 404, as organisation_id does.
# Why:   a client filters the whole inbox on the server; filtering the pages it
#        already loaded would miss a hit on page 2 and count wrong. And a search
#        that looks at more than the row shows would tell through its counts
#        what the reader may not see.
RSpec.describe 'API V1 notifications filters', :ci_guard, type: :request do
  let(:alpha) { create(:organisation, name: 'Ahornwerk Testbetrieb') }
  let(:beta) { create(:organisation, name: 'Birkenhof Beispiel') }
  let(:foreign) { create(:organisation, name: 'Fremdland Muster') }
  let(:user) { create(:user) }
  let(:alpha_project) { ActsAsTenant.with_tenant(alpha) { create(:project, organisation: alpha, name: 'Kiefernweg') } }
  let(:hidden_project) { ActsAsTenant.with_tenant(alpha) { create(:project, organisation: alpha, name: 'Lärchenpfad') } }
  let(:beta_project) { ActsAsTenant.with_tenant(beta) { create(:project, organisation: beta, name: 'Eschenallee') } }

  before do
    make_token_owner_a_member(user, alpha, projects: [alpha_project])
    make_token_owner_a_member(user, beta, projects: [beta_project])
    ActsAsTenant.with_tenant(alpha) do
      ProjectPermission.find_by!(user: user, project: alpha_project)
                       .update!(meetings_access: 'read_write', notes_access: 'read_write')
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def token(organisations: [alpha, beta])
    build(:personal_access_token, user: user, organisations: organisations, read_only: true).tap do |pat|
      pat.token_hash = nil
      pat.token_prefix = nil
      pat.generate_token!
    end
  end

  let(:reader_token) { token }

  def list(pat: reader_token, **query)
    get '/api/v1/notifications', params: query, headers: { 'Authorization' => "Bearer #{pat.token}" }
    response
  end

  # A query string written by hand: rack-test drops an empty list and cannot send `[]=`.
  def list_raw(query_string, pat: reader_token)
    get "/api/v1/notifications?#{query_string}", headers: { 'Authorization' => "Bearer #{pat.token}" }
    response
  end

  # Several requests from one line of an example (a loop) run the same statements from
  # the same call stack, which Prosopite reads as an N+1; each request alone is scanned.
  def each_request(items, &) = Prosopite.pause { items.each(&) }

  def ids = response.parsed_body['data'].pluck('id')
  def meta = response.parsed_body['meta']

  def ticket_in(organisation, project, title)
    ActsAsTenant.with_tenant(organisation) do
      create(:ticket, project: project, organisation: organisation, creator: user, title: title)
    end
  end

  def row(organisation, notifiable:, project: nil, event_type: 'system_message', state: 'queued', at: 1.hour.ago,
          payload: nil)
    ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: user, organisation: organisation, notifiable: notifiable, project: project,
                            event_type: event_type, state: state, created_at: at,
                            **(payload ? { payload: payload } : {}))
    end
  end

  def project_event(action, parameters, at: 1.hour.ago)
    row(alpha, notifiable: alpha_project, project: alpha_project, event_type: 'project_announcement', at: at,
               payload: { 'action' => action, 'parameters' => parameters })
  end

  def bad_request_message
    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to include('error' => 'bad_request', 'code' => 'invalid_input')
    response.parsed_body['message']
  end

  def not_found!
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq('error' => 'not_found', 'code' => 'not_found')
  end

  describe 'organisation_ids[]' do
    let(:alpha_ticket) { ticket_in(alpha, alpha_project, 'Ventil prüfen') }
    let(:beta_ticket) { ticket_in(beta, beta_project, 'Zaun streichen') }
    let!(:alpha_rows) { Array.new(3) { row(alpha, notifiable: alpha_ticket, project: alpha_project) } }
    let!(:beta_rows) { Array.new(2) { row(beta, notifiable: beta_ticket, project: beta_project) } }

    it 'narrows the rows and all three counters to the chosen organisations' do
      list
      expect(meta['unread_total']).to eq(5)

      list(organisation_ids: [beta.id])
      expect(response).to have_http_status(:ok)
      expect(ids).to match_array(beta_rows.map(&:id))
      expect(meta.slice('total', 'unread_total')).to eq('total' => 2, 'unread_total' => 2)
      expect(meta['by_organisation']).to eq([{ 'id' => beta.id, 'name' => beta.name, 'unread' => 2 }])

      list(organisation_ids: [beta.id, alpha.id, beta.id])
      expect(meta.slice('total', 'unread_total')).to eq('total' => 5, 'unread_total' => 5)
      expect(meta['by_organisation'].pluck('id')).to eq([alpha.id, beta.id])
    end

    it 'takes an id without dashes and in capitals like organisation_id does' do
      list(organisation_ids: [beta.id.delete('-').upcase])
      expect(ids).to match_array(beta_rows.map(&:id))
    end

    it 'treats an empty choice, a blank entry and a blank value as no choice' do
      list
      whole = [ids.sort, meta]

      each_request(%w[organisation_ids[]= organisation_ids= organisation_ids[]=%20]) do |query|
        list_raw(query)
        expect(response).to have_http_status(:ok)
        expect([ids.sort, meta]).to eq(whole)
      end
    end

    it 'answers 400 together with organisation_id; each of the two alone answers 200' do
      list(organisation_id: alpha.id, organisation_ids: [beta.id])
      expect(bad_request_message).to eq('organisation_id und organisation_ids[] lassen sich nicht kombinieren')

      list(organisation_id: foreign.id, organisation_ids: [beta.id])
      expect(bad_request_message).to eq('organisation_id und organisation_ids[] lassen sich nicht kombinieren')

      list(organisation_id: alpha.id)
      expect(response).to have_http_status(:ok)
      list(organisation_ids: [beta.id])
      expect(response).to have_http_status(:ok)
    end

    it 'answers 404 for an organisation outside the token, as organisation_id does; inside it answers 200' do
      make_token_owner_a_member(user, foreign)

      list(organisation_id: foreign.id)
      not_found!
      list(organisation_ids: [alpha.id, foreign.id])
      not_found!

      list(organisation_ids: [alpha.id])
      expect(response).to have_http_status(:ok)
    end

    it 'answers 404 for an organisation of the token the person left, and for one that does not exist' do
      ActsAsTenant.with_tenant(beta) { Membership.find_by!(user: user, organisation: beta).update!(active: false) }

      list(organisation_ids: [beta.id])
      not_found!
      list(organisation_ids: [SecureRandom.uuid])
      not_found!

      list(organisation_ids: [alpha.id])
      expect(response).to have_http_status(:ok)
      expect(ids).to match_array(alpha_rows.map(&:id))
    end

    it 'answers 400 for an entry that is no UUID; a UUID answers 200' do
      list(organisation_ids: [alpha.id, 'not-a-uuid'])
      expect(bad_request_message).to eq('ungültiger Eintrag in organisation_ids[]: "not-a-uuid" (erwartet ist eine UUID)')

      list(organisation_ids: [alpha.id])
      expect(response).to have_http_status(:ok)
    end

    it 'answers 400 for a plain value or a hash instead of a list; the list answers 200' do
      list_raw("organisation_ids=#{alpha.id}")
      expect(bad_request_message).to eq('ungültiger Wert für organisation_ids (erwartet ist eine Liste, organisation_ids[])')
      list_raw("organisation_ids[x]=#{alpha.id}")
      expect(bad_request_message).to eq('ungültiger Wert für organisation_ids (erwartet ist eine Liste, organisation_ids[])')

      list_raw("organisation_ids[]=#{alpha.id}")
      expect(response).to have_http_status(:ok)
    end

    it 'answers 400 for more than 100 entries; 100 entries are read' do
      ids = Array.new(100) { SecureRandom.uuid }
      list(organisation_ids: ids + [alpha.id])
      expect(bad_request_message).to eq('zu viele Einträge in organisation_ids[] (höchstens 100)')

      # The additional spelling is the same choice. The valid-size list reaches the scope check.
      list(organisation_ids: ids + [ids.first.delete('-').upcase])
      not_found!

      list(organisation_ids: [alpha.id] * 100)
      expect(response).to have_http_status(:ok)
    end

    it 'answers 404 for a project outside the chosen organisations; inside them it answers 200' do
      list(project_id: alpha_project.id, organisation_ids: [beta.id])
      not_found!

      list(project_id: alpha_project.id, organisation_ids: [beta.id, alpha.id])
      expect(response).to have_http_status(:ok)
      expect(ids).to match_array(alpha_rows.map(&:id))
      expect(meta['by_organisation'].pluck('id')).to eq([alpha.id])
    end
  end

  describe 'kinds[]' do
    let(:alpha_ticket) { ticket_in(alpha, alpha_project, 'Ventil prüfen') }
    let!(:rows) do
      %w[mention ticket_assigned ticket_unassigned ticket_commented ticket_status_changed ticket_blocker
         system_message].index_with { |type| row(alpha, notifiable: alpha_ticket, project: alpha_project, event_type: type) }
    end
    let!(:meeting) { project_event('meeting_created', { 'meeting_title' => 'Runde am Kiefernweg' }) }
    let!(:meeting_moved) { project_event('meeting_moved_in', { 'meeting_title' => 'Runde zwei', 'from_project_name' => 'X' }) }
    # A note event that also names a meeting title behind it is about the note:
    # Inbox::RowKind takes the first object of PROJECT_OBJECTS that the event names.
    let!(:note) { project_event('note_created', { 'note_title' => 'Notiz Kiefer', 'meeting_title' => 'Runde Kiefer' }) }
    let!(:announcement) { project_event('updated', { 'name' => 'Kiefernweg' }) }

    it 'finds the rows of each kind, a withdrawn assignment and the meeting events included' do
      expected = {
        'mention' => [rows['mention']],
        'assignment' => [rows['ticket_assigned'], rows['ticket_unassigned']],
        'comment' => [rows['ticket_commented']],
        'status' => [rows['ticket_status_changed']],
        'meeting' => [meeting, meeting_moved]
      }
      each_request(expected) do |kind, matching|
        list(kinds: [kind])
        expect(response).to have_http_status(:ok)
        expect(ids).to match_array(matching.map(&:id)), kind
        expect(meta.slice('total', 'unread_total')).to eq('total' => matching.size, 'unread_total' => matching.size)
        expect(meta['by_organisation']).to include('id' => alpha.id, 'name' => alpha.name, 'unread' => matching.size)
      end
    end

    it 'adds the kinds of one choice up and reads them like status (trimmed, any case)' do
      list(kinds: ['mention', ' Comment ', 'mention'])
      expect(ids).to match_array([rows['mention'], rows['ticket_commented']].map(&:id))
    end

    it 'leaves the rows of no kind to the list without kinds[]' do
      list
      expect(ids).to include(rows['ticket_blocker'].id, rows['system_message'].id, note.id, announcement.id)
      expect(meta['unread_total']).to eq(11)

      list(kinds: %w[mention assignment comment status meeting])
      expect(ids).not_to include(rows['ticket_blocker'].id, rows['system_message'].id, note.id, announcement.id)
      expect(meta['unread_total']).to eq(7)
    end

    it 'treats an empty choice as no choice' do
      list
      whole = [ids.sort, meta]
      list_raw('kinds[]=')
      expect([ids.sort, meta]).to eq(whole)
    end

    it 'answers 400 for an unknown kind and for a kind for conversations; a known kind answers 200' do
      list(kinds: %w[mention conversation])
      expect(bad_request_message)
        .to eq('ungültige Art in kinds[]: "conversation" (erwartet ist eine von mention, assignment, comment, status, meeting)')
      list(kinds: ['messages'])
      expect(bad_request_message).to include('ungültige Art in kinds[]: "messages"')

      list(kinds: ['mention'])
      expect(response).to have_http_status(:ok)
    end

    it 'answers 400 for a plain value instead of a list; the list answers 200' do
      list_raw('kinds=mention')
      expect(bad_request_message).to eq('ungültiger Wert für kinds (erwartet ist eine Liste, kinds[])')

      list_raw('kinds[]=mention')
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'q' do
    let!(:valve) { ticket_in(alpha, alpha_project, 'Ventil prüfen am Kessel') }
    let!(:fence) { ticket_in(beta, beta_project, 'Zaun streichen') }
    let!(:odd) { ticket_in(alpha, alpha_project, 'Rabatt 50% auf_Teile') }
    let(:actor) { create(:user, first_name: 'Quirin', last_name: 'Quastenflosser') }
    let!(:valve_row) do
      row(alpha, notifiable: valve, project: alpha_project, event_type: 'ticket_commented').tap do |made|
        made.update_columns(actor_id: actor.id)
      end
    end
    let!(:fence_row) { row(beta, notifiable: fence, project: beta_project, event_type: 'ticket_commented') }
    let!(:odd_row) { row(alpha, notifiable: odd, project: alpha_project) }

    it 'finds a ticket by part of its title, whatever the case' do
      list(q: 'KESSEL')
      expect(ids).to eq([valve_row.id])
      expect(meta.slice('total', 'unread_total')).to eq('total' => 1, 'unread_total' => 1)
      expect(meta['by_organisation']).to eq([{ 'id' => alpha.id, 'name' => alpha.name, 'unread' => 1 },
                                             { 'id' => beta.id, 'name' => beta.name, 'unread' => 0 }])
    end

    it 'finds a ticket by its number, with and without #' do
      list(q: "##{fence.number}")
      expect(ids).to include(fence_row.id)
      list(q: fence.number.to_s)
      expect(ids).to include(fence_row.id)
      list(q: "##{fence.number}#")
      expect(ids).to be_empty
    end

    it 'matches a number only whole, never as a part of a longer number' do
      short = ticket_in(alpha, alpha_project, 'Leiter holen').tap { |ticket| ticket.update_columns(number: 9012) }
      long = ticket_in(alpha, alpha_project, 'Leiter tragen').tap { |ticket| ticket.update_columns(number: 90_123) }
      short_row = row(alpha, notifiable: short, project: alpha_project)
      long_row = row(alpha, notifiable: long, project: alpha_project)

      list(q: '#9012')
      expect(ids).to eq([short_row.id])
      list(q: '9012')
      expect(ids).to eq([short_row.id])
      list(q: '#90123')
      expect(ids).to eq([long_row.id])
      list(q: '901')
      expect(ids).to be_empty
    end

    it 'finds the rows of an organisation by part of its name' do
      list(q: 'birkenhof')
      expect(ids).to eq([fence_row.id])
    end

    it 'takes % and _ as they are' do
      list(q: '50%')
      expect(ids).to eq([odd_row.id])
      list(q: '%')
      expect(ids).to eq([odd_row.id])
      list(q: 'Rabatt_50')
      expect(ids).to be_empty
      list(q: 'auf_Teile')
      expect(ids).to eq([odd_row.id])
    end

    it 'treats white space alone as no search' do
      list
      whole = [ids.sort, meta]
      list(q: "  \t ")
      expect([ids.sort, meta]).to eq(whole)
    end

    it 'never searches the sentence, the payload, the project or the actor' do
      list(q: 'Kiefernweg')
      expect(ids).to be_empty
      list(q: 'A new item was created')
      expect(ids).to be_empty
      list(q: 'Quirin')
      expect(ids).to be_empty
      list(q: 'Quastenflosser')
      expect(ids).to be_empty
    end

    it 'answers 400 above 200 characters; 200 characters are a search' do
      list(q: 'a' * 201)
      expect(bad_request_message).to eq('ungültiger Wert für q (höchstens 200 Zeichen)')

      list(q: 'a' * 200)
      expect(response).to have_http_status(:ok)
    end

    it 'answers 400 for a list or a hash instead of a text; the text answers 200' do
      list_raw('q[]=Ventil')
      expect(bad_request_message).to eq('ungültiger Wert für q (erwartet ist ein Text)')
      list_raw('q[a]=Ventil')
      expect(bad_request_message).to eq('ungültiger Wert für q (erwartet ist ein Text)')

      list_raw('q=Ventil')
      expect(ids).to eq([valve_row.id])
    end

    # The refusals of the filters speak the token owner's language: German for the
    # owner of the examples above (the profile default), English here.
    it 'answers a refusal in English for a token owner who reads English' do
      user.update!(language_preference: 'en')

      list(q: 'a' * 201)
      expect(bad_request_message).to eq('invalid q (at most 200 characters)')
      list(organisation_ids: Array.new(101) { SecureRandom.uuid })
      expect(bad_request_message).to eq('too many organisation_ids[] (at most 100)')
      list(kinds: ['conversation'])
      expect(bad_request_message)
        .to eq('invalid kinds[] "conversation" (expected any of mention, assignment, comment, status, meeting)')
    end

    it 'answers 400 for a NUL character; the same text without it answers 200' do
      list_raw('q=Ven%00til')
      expect(bad_request_message).to eq('ungültiger Wert für q (enthält ein NUL-Zeichen)')

      list_raw('q=Ventil')
      expect(response).to have_http_status(:ok)
    end
  end

  # What a row does not show is not searched, and the counters tell nothing about it either.
  describe 'search after the rights' do
    let!(:visible) { ticket_in(alpha, alpha_project, 'Sichtbar-Ahornblatt') }
    let!(:visible_row) { row(alpha, notifiable: visible, project: alpha_project) }

    def nothing_found
      list(q: 'kein-treffer-zu-finden')
      [ids, meta.except('since', 'arrived_since')]
    end

    it 'finds no row and counts nothing for the title of a ticket in a project the person cannot read' do
      hidden = ticket_in(alpha, hidden_project, 'Geheim-Luchspfote')
      row(alpha, notifiable: hidden, project: hidden_project)

      list(q: 'Luchspfote')
      expect([ids, meta.except('since', 'arrived_since')]).to eq(nothing_found)
      expect(meta.slice('total', 'unread_total')).to eq('total' => 0, 'unread_total' => 0)
      expect(meta['by_organisation'].pluck('unread')).to eq([0, 0])

      list(q: 'Ahornblatt')
      expect(ids).to eq([visible_row.id])
      expect(meta['unread_total']).to eq(1)
    end

    context 'with a row about a conversation, whose title the answer withholds' do
      let(:gamma) { create(:organisation, name: 'Gamma Gruppe') }
      let(:author) { create(:user) }
      let!(:conversation) do
        Prosopite.pause do
          ActsAsTenant.with_tenant(gamma) do
            role = create(:admin_role, organisation: gamma)
            [author, user].each { |person| create(:membership, user: person, organisation: gamma, role: role, active: true) }
            Actors::StartConversation.call(
              organisation: gamma, current_user: author,
              params: { title: 'Budget-Okapi', body: 'Text der Unterhaltung', recipient_ids: [user.id] }
            ).then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
          end
        end
      end
      let(:gamma_token) { token(organisations: [alpha, gamma]) }

      it 'finds no row and counts nothing for its title; the visible title is found' do
        list(pat: gamma_token)
        expect(meta['unread_total']).to eq(2)

        list(q: 'Budget-Okapi', pat: gamma_token)
        expect(ids).to be_empty
        expect(meta.slice('total', 'unread_total')).to eq('total' => 0, 'unread_total' => 0)
        expect(meta['by_organisation'].pluck('unread')).to eq([0, 0])

        list(q: 'Ahornblatt', pat: gamma_token)
        expect(ids).to eq([visible_row.id])
      end

      it 'lists the row under its organisation name and under no kind' do
        list(q: 'Gamma Gruppe', pat: gamma_token)
        expect(ids.size).to eq(1)
        expect(response.parsed_body['data'].first).to include('event_type' => 'conversation_posted', 'ticket' => nil)

        list(q: 'Gamma Gruppe', kinds: %w[mention assignment comment status meeting], pat: gamma_token)
        expect(ids).to be_empty
      end
    end
  end

  # Rights first, then organisations, kinds and search, then the read state and the page.
  describe 'counting and pages' do
    let(:alpha_ticket) { ticket_in(alpha, alpha_project, 'Alltag') }
    let(:target_ticket) { ticket_in(beta, beta_project, 'Seltener Fund Nachtfalter') }
    let!(:newer) { Array.new(30) { |i| row(alpha, notifiable: alpha_ticket, project: alpha_project, at: (i + 1).minutes.ago) } }
    let!(:target) { row(beta, notifiable: target_ticket, project: beta_project, event_type: 'mention', at: 2.days.ago) }
    let!(:read_mention) do
      row(beta, notifiable: target_ticket, project: beta_project, event_type: 'mention', state: 'read', at: 3.days.ago)
    end

    it 'reaches a row of page 2 through a kind and through the search, with the right totals' do
      list
      expect(ids.size).to eq(25)
      expect(ids).not_to include(target.id)
      expect(meta.slice('total', 'unread_total')).to eq('total' => 31, 'unread_total' => 31)
      list(page: 2)
      expect(ids).to include(target.id)

      list(kinds: ['mention'])
      expect(ids).to eq([target.id])
      expect(meta.slice('total', 'unread_total')).to eq('total' => 1, 'unread_total' => 1)

      list(q: 'Nachtfalter')
      expect(ids).to eq([target.id])
      expect(meta.slice('total', 'unread_total', 'page')).to eq('total' => 1, 'unread_total' => 1, 'page' => 1)
    end

    it 'counts total by the whole query and unread_total by the filters, whatever status says' do
      list(kinds: ['mention'], status: 'read')
      expect(ids).to eq([read_mention.id])
      expect(meta.slice('total', 'unread_total')).to eq('total' => 1, 'unread_total' => 1)
      expect(meta['by_organisation']).to eq([{ 'id' => alpha.id, 'name' => alpha.name, 'unread' => 0 },
                                             { 'id' => beta.id, 'name' => beta.name, 'unread' => 1 }])

      list(kinds: ['mention'], status: 'all')
      expect(meta.slice('total', 'unread_total')).to eq('total' => 2, 'unread_total' => 1)
    end

    it 'sums by_organisation to unread_total under every filter' do
      each_request([{}, { kinds: ['mention'] }, { q: 'Alltag' }, { organisation_ids: [alpha.id] }, { status: 'all', q: 'a' }]) do |query|
        list(**query)
        expect(meta['by_organisation'].sum { |entry| entry['unread'] }).to eq(meta['unread_total']), query.inspect
      end
    end
  end
end
