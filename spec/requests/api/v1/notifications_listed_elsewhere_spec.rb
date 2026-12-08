# frozen_string_literal: true

require 'rails_helper'

# What:  GET /api/v1/notifications with listed_elsewhere (API 1.18.0, capability
#        notifications.listed_elsewhere). `exclude` leaves out the rows about a
#        conversation in the organisations where conversations are on
#        (Inbox::ListedElsewhere), in the rows, in total, in unread_total and in
#        by_organisation alike. `include`, a blank value and no parameter answer
#        as before 1.18. Anything else is a 400.
# Why:   a client that lists conversations in a place of their own would show a
#        new message twice, once there and once in its notifications, and count
#        it twice. Leaving the rows out after loading them would count wrong: the
#        counters are the server's. And a client that does not send the parameter
#        must read what it read before.
RSpec.describe 'API V1 notifications listed_elsewhere', :ci_guard, type: :request do
  include_context 'with conversations over a token'

  let(:project) { in_org(north) { create(:project, organisation: north, name: 'Kiefernweg') } }
  let(:ticket) { in_org(north) { create(:ticket, project: project, organisation: north, creator: author, title: 'Zaun streichen') } }

  let!(:ticket_row) do
    in_org(north) do
      grant_project_access(reader, project, :tickets, 'read_only')
      create(:notification, recipient: reader, organisation: north, notifiable: ticket, project: project,
                            event_type: 'system_message', state: 'queued', created_at: 1.hour.ago)
    end
  end
  let!(:on_conversation) { start_conversation(north, title: 'Angebot Musterprojekt') }
  let!(:off_conversation) { start_conversation(quiet, title: 'Abgeschaltet') }

  # The reader's inbox row about a conversation (asked several times in an example).
  def row_about(conversation)
    Prosopite.pause do
      in_org(conversation.organisation) do
        Notification.find_by!(recipient: reader, notifiable_type: 'Conversation', notifiable_id: conversation.id)
      end
    end
  end

  def list(pat = token_for(read_only: true), **query)
    get '/api/v1/notifications', params: query, headers: bearer(pat)
  end

  def ids = data.pluck('id')
  def unread_of(organisation) = meta['by_organisation'].find { |entry| entry['id'] == organisation.id }&.fetch('unread')

  it 'lists and counts the rows about a conversation when the parameter is not sent' do
    list

    expect(response).to have_http_status(:ok)
    expect(ids).to contain_exactly(ticket_row.id, row_about(on_conversation).id, row_about(off_conversation).id)
    expect(meta).to include('total' => 3, 'unread_total' => 3)
    expect(unread_of(north)).to eq(2)
    expect(unread_of(quiet)).to eq(1)
  end

  it 'answers include and a blank value like no parameter' do
    list
    plain = response.parsed_body

    each_request(['include', 'INCLUDE', ' include ', '']) do |value|
      list(listed_elsewhere: value)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(plain), "listed_elsewhere=#{value.inspect}"
    end
  end

  it 'leaves the rows about a conversation out where conversations are on, in the rows and in every counter' do
    list(listed_elsewhere: 'exclude')

    expect(response).to have_http_status(:ok)
    expect(ids).to contain_exactly(ticket_row.id, row_about(off_conversation).id)
    expect(meta).to include('total' => 2, 'unread_total' => 2)
    expect(unread_of(north)).to eq(1)
    expect(unread_of(quiet)).to eq(1)
  end

  # API 1.22: a bundle is made of the rows the request lets through.
  it 'leaves them out of a list of bundles as well, and bundles them without it' do
    list(listed_elsewhere: 'exclude', bundle: 'subject')

    expect(ids).to contain_exactly(ticket_row.id, row_about(off_conversation).id)
    expect(meta).to include('total' => 2, 'unread_total' => 2)

    list(bundle: 'subject')

    expect(ids).to contain_exactly(ticket_row.id, row_about(on_conversation).id, row_about(off_conversation).id)
    expect(data.pluck('bundle')).to all(include('total' => 1, 'unread' => 1))
    expect(meta).to include('total' => 3, 'unread_total' => 3)
  end

  it 'keeps the row where conversations are off: there it has no other place' do
    list(listed_elsewhere: 'exclude', organisation_ids: [quiet.id])

    expect(ids).to eq([row_about(off_conversation).id])
    expect(meta).to include('total' => 1, 'unread_total' => 1)
  end

  it 'follows the switch of the organisation as it stands at the request' do
    Prosopite.pause do
      north.update!(conversations_enabled: false)
      list(listed_elsewhere: 'exclude')
      expect(ids).to include(row_about(on_conversation).id)
      expect(meta).to include('total' => 3, 'unread_total' => 3)

      north.update!(conversations_enabled: true)
      quiet.update!(conversations_enabled: true)
      list(listed_elsewhere: 'exclude')
      expect(ids).to eq([ticket_row.id])
      expect(meta).to include('total' => 1, 'unread_total' => 1)
    end
  end

  it 'follows the switch of the instance: on for every organisation' do
    switch_conversations(on: true)

    list(listed_elsewhere: 'exclude')

    expect(ids).to eq([ticket_row.id])
    expect(meta).to include('total' => 1, 'unread_total' => 1)
    expect(unread_of(quiet)).to eq(0)
  end

  it 'narrows together with the other filters, and the counters follow' do
    Prosopite.pause do
      in_org(north) { row_about(on_conversation).update!(state: 'read', read_at: Time.current) }

      list(listed_elsewhere: 'exclude', status: 'all', organisation_id: north.id)
      expect(ids).to eq([ticket_row.id])
      expect(meta).to include('total' => 1, 'unread_total' => 1)

      list(status: 'all', organisation_id: north.id)
      expect(ids).to contain_exactly(ticket_row.id, row_about(on_conversation).id)
      expect(meta).to include('total' => 2, 'unread_total' => 1)

      list(listed_elsewhere: 'exclude', status: 'all', organisation_ids: [north.id, quiet.id])
      expect(ids).to contain_exactly(ticket_row.id, row_about(off_conversation).id)
      expect(meta).to include('total' => 2, 'unread_total' => 2)
      expect(meta['by_organisation'].pluck('id')).to contain_exactly(north.id, quiet.id)
    end
  end

  it 'refuses any other value' do
    each_request(['only', 'true', 'exclude,include']) do |value|
      list(listed_elsewhere: value)
      expect(response).to have_http_status(:bad_request), "listed_elsewhere=#{value.inspect}: #{response.status}"
      expect(response.parsed_body).to include('error' => 'bad_request', 'code' => 'invalid_input')
      expect(response.parsed_body['message']).to include('listed_elsewhere')
    end
    Prosopite.pause do
      get '/api/v1/notifications?listed_elsewhere[]=exclude', headers: bearer(token_for)
      expect(response).to have_http_status(:bad_request)
      get '/api/v1/notifications?listed_elsewhere[a]=exclude', headers: bearer(token_for)
      expect(response).to have_http_status(:bad_request)
      # The counterpart: the value the endpoint knows is answered.
      list(listed_elsewhere: 'exclude')
      expect(response).to have_http_status(:ok)
    end
  end

  it 'changes nothing for the MCP inbox, which does not know the parameter' do
    page = Notifications::InboxQuery.call(user: reader, reach: token_for.reach, status: nil)

    expect(page.rows.map(&:id)).to contain_exactly(ticket_row.id, row_about(on_conversation).id, row_about(off_conversation).id)
    expect(page.unread_total).to eq(3)
  end
end
