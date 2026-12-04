# frozen_string_literal: true

require 'rails_helper'

# What:  the token inbox (GET /api/v1/notifications and the MCP tool
#        list_notifications) about a conversation: a participant gets the row
#        of the event, and the whole answer names neither the conversation's
#        title, nor a word of a message, nor the project the conversation is
#        labelled with. Somebody who left gets no row, and an action on the
#        kept id answers like a missing one.
# Why:   Notifications::Serializer names the subject of a row by its title
#        (`notifiable.title`), and a conversation has one. A conversation is not
#        read through a token; its title is for the people in it, on its own
#        page. The rule for the row is Notification.readable
#        (conversation_row_access_spec.rb); this spec reads the whole body of
#        both doors.
RSpec.describe 'Token inbox: rows about a conversation', :ci_guard, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:reader) { create(:user, first_name: 'Lea', last_name: 'Leserin') }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }
  let(:title) { 'Budget-Giraffe' }
  let(:text) { 'Vertraulich-Okapi: das Angebot liegt bei 40.000 Euro.' }

  let!(:conversation) do
    Prosopite.pause do
      in_org do
        role = create(:admin_role, organisation: organisation)
        [author, reader].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
        Actors::StartConversation.call(
          organisation: organisation, current_user: author,
          params: { title: title, body: text, recipient_ids: [reader.id], project_id: project.id }
        ).then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
      end
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def token_for(user, read_only: true)
    token = build(:personal_access_token, user: user, organisations: [organisation], read_only: read_only)
    token.token_hash = nil
    token.token_prefix = nil
    token.generate_token!
    token
  end

  def headers_for(user, **options)
    { 'Authorization' => "Bearer #{token_for(user, **options).token}" }
  end

  def rest(user)
    get '/api/v1/notifications', params: { status: 'all' }, headers: headers_for(user)
    expect(response).to have_http_status(:ok)
    response.body
  end

  def mcp(user)
    post '/api/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/call',
                               params: { name: 'list_notifications', arguments: { status: 'all' } } }.to_json,
                     headers: headers_for(user).merge('CONTENT_TYPE' => 'application/json')
    expect(response).to have_http_status(:ok)
    response.body
  end

  def row_of(user)
    in_org { Notification.find_by!(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id) }
  end

  def leave!(user)
    in_org { ConversationParticipant.where(conversation_id: conversation.id, user_id: user.id).delete_all }
  end

  # The setup holds what the examples deny: a title, a text and a label.
  it 'starts from a conversation with a title, a message and a labelled project' do
    in_org do
      expect(conversation.title).to eq(title)
      expect(conversation.project).to eq(project)
      expect(conversation.conversation_posts.sole.plain_text_version).to include('Vertraulich-Okapi')
    end
    expect(row_of(reader)).to have_attributes(event_type: 'conversation_posted', project_id: nil, state: 'queued')
  end

  { 'REST' => :rest, 'MCP' => :mcp }.each do |door, call|
    describe door do
      it 'gives a participant the row of the event without the title, the text and the label' do
        body = public_send(call, reader)

        expect(body).to include(row_of(reader).id)
        expect(body).to include('conversation_posted')
        expect(body).not_to include(title)
        expect(body).not_to include('Okapi')
        expect(body).not_to include('40.000')
        expect(body).not_to include(project.name)
      end

      it 'gives nothing to somebody who left the conversation' do
        id = row_of(reader).id
        leave!(reader)

        body = public_send(call, reader)

        expect(body).not_to include(id)
        expect(body).not_to include(conversation.id)
        expect(body).not_to include('conversation_posted')
      end

      it 'gives nothing to an account admin who does not take part' do
        admin = create(:user)
        id = in_org do
          # The role of the two people in the conversation: an admin of the account.
          role = Membership.find_by!(user_id: author.id, organisation_id: organisation.id).role
          expect(role.title).to eq('account_admin')
          create(:membership, user: admin, organisation: organisation, active: true, role: role)
          row_of(reader).dup.tap { |row| row.update!(recipient: admin, dedupe_fingerprint: SecureRandom.hex(16)) }.id
        end

        body = public_send(call, admin)

        expect(body).not_to include(id)
        expect(body).not_to include('conversation_posted')
      end
    end
  end

  # The shape of the row, field by field: the subject is named by type and id
  # and has no title; there is no project and no ticket; the sentence is the
  # event's.
  it 'names the subject by type and id only (REST)' do
    data = JSON.parse(rest(reader)).fetch('data')
    row = data.find { |entry| entry['id'] == row_of(reader).id }

    expect(row['notifiable']).to eq('type' => 'Conversation', 'id' => conversation.id, 'title' => nil)
    expect(row['project']).to be_nil
    expect(row['ticket']).to be_nil
    locale = reader.language_preference.presence || I18n.default_locale
    expect(row['message']).to eq(I18n.t('notifications.messages.conversation_posted', actor: 'Ada Autorin', locale: locale))
    expect(row['payload'].keys).to match_array(%w[first_post_id last_post_id post_ids actor_ids])
  end

  describe 'an action on the row' do
    it 'reads the row of a participant' do
      post "/api/v1/notifications/#{row_of(reader).id}/mark_as_read", headers: headers_for(reader, read_only: false)

      expect(response).to have_http_status(:ok)
      expect(row_of(reader).state).to eq('read')
    end

    it 'answers a kept id like a missing one after the person left, and changes nothing' do
      row = row_of(reader)
      leave!(reader)

      %w[mark_as_read archive].each do |action|
        post "/api/v1/notifications/#{row.id}/#{action}", headers: headers_for(reader, read_only: false)
        expect(response).to have_http_status(:not_found)
      end
      post '/api/v1/notifications/mark_all_as_read', headers: headers_for(reader, read_only: false)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig('data', 'marked_read_ids')).to eq([])
      expect(row.reload).to have_attributes(state: 'queued', read_at: nil, archived_at: nil)
    end
  end

  # In the application the lists of the notifications leave this row to the
  # place of the conversations where conversations are switched on. A token has
  # one inbox: it lists the row, counts it and reads it, switched on or not.
  describe 'where conversations are switched on in the organisation' do
    before { organisation.update!(conversations_enabled: true) }

    def expect_listed_and_counted(answer)
      expect(Conversations.enabled_in?(organisation)).to be(true)
      expect(answer.fetch('data').pluck('id')).to eq([row_of(reader).id])
      expect(answer.dig('meta', 'unread_total')).to eq(1)
      expect(answer.dig('meta', 'by_organisation')).to eq([{ 'id' => organisation.id, 'name' => 'Nord GmbH', 'unread' => 1 }])
    end

    it 'lists and counts the row for a participant (REST)' do
      expect_listed_and_counted(JSON.parse(rest(reader)))
    end

    it 'lists and counts the row for a participant (MCP)' do
      expect_listed_and_counted(JSON.parse(JSON.parse(mcp(reader)).dig('result', 'content', 0, 'text')))
    end

    it 'reads the row with mark all as read' do
      id = row_of(reader).id

      post '/api/v1/notifications/mark_all_as_read', headers: headers_for(reader, read_only: false)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig('data', 'marked_read_ids')).to eq([id])
      expect(row_of(reader).state).to eq('read')
    end
  end
end
