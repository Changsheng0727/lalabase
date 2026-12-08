# frozen_string_literal: true

require 'rails_helper'

# What:  a member is removed from an organisation and comes back, invited into
#        the organisation or into another conversation. The conversations they
#        took part in before stay closed to them, at every door; the one they
#        come back into opens.
# Why:   the end of a membership ends the participations it held
#        (ConversationParticipationRelease). A row that outlived the membership
#        opened the old conversations again with the next membership.
# How:   web requests and requests over a token; every refusal stands beside the
#        same request for the new conversation, which answers.
RSpec.describe 'A conversation after its member was removed', :ci_guard, type: :request do
  include_context 'with conversations over a token'

  let!(:old) { start_conversation(north, title: 'Altes Angebot', body: 'Vor dem Abschied.') }

  before do
    Prosopite.pause
    write(old, body: 'Noch etwas Altes.')
    in_org(north) do
      membership = Membership.find_by!(user_id: reader.id, organisation_id: north.id)
      expect(RemoveMembershipService.new(membership: membership, admin: User.find(author.id)).call).to be(true)
    end
  end

  after { Prosopite.resume }

  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html' }

  def invitation(conversation: nil, role: nil)
    in_org(north) do
      create(:invitation, organisation: north, email: reader.email, inviter: author, sent_at: 1.hour.ago,
                          role: role || Role.guest_for(north), conversation_only: conversation.present?).tap do |sent|
        create(:conversation_invitation, invitation: sent, conversation: conversation, added_by: author) if conversation
      end
    end
  end

  def accept!(sent)
    in_org(north) do
      result = Actors::AcceptInvitation.new(invitation: sent, current_user: User.find(reader.id)).call
      expect(result).to be_success
    end
  end

  def row_of(conversation)
    in_org(north) { Notification.find_by!(recipient_id: reader.id, notifiable_type: 'Conversation', notifiable_id: conversation.id) }
  end

  def newest_post(conversation) = posts_of(conversation).last

  shared_examples 'the old conversation stays closed' do
    it 'answers the 404 of a conversation that does not exist on its page, its timeline and its read, and opens the new one' do
      {
        'the page' => ->(conversation) { get organisation_conversation_path(north, conversation) },
        'the timeline' => lambda { |conversation|
          get timeline_organisation_conversation_path(north, conversation, after: 0), headers: stream_headers
        },
        'the read' => lambda { |conversation|
          patch read_organisation_conversation_path(north, conversation), params: { up_to: newest_post(conversation).id },
                                                                          headers: stream_headers
        }
      }.each do |door, request|
        sign_in reader
        request.call(fresh)
        expect(response).to have_http_status(:ok), "#{door} of the new conversation answered #{response.status}"
        sign_in reader
        request.call(old)
        expect(response).to have_http_status(:not_found), "#{door} of the old conversation answered #{response.status}"
      end
    end

    it 'lists it in neither list, beside the new one' do
      sign_in reader
      get organisation_conversations_path(north)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(fresh.id)
      expect(response.body).not_to include(old.id, 'Altes Angebot')

      get all_conversations_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(fresh.id)
      expect(response.body).not_to include(old.id, 'Altes Angebot')
    end

    it 'counts its inbox row nowhere and keeps it stored, beside the row of the new one' do
      kept = row_of(old)
      expect(kept).to be_unread
      new_row = row_of(fresh)

      readable = in_org(north) { Notification.readable(Notification.where(id: [kept.id, new_row.id]), User.find(reader.id), north) }
      expect(readable.pluck(:id)).to eq([new_row.id])
      unread = in_org(north) { Notification.inbox_unread(User.find(reader.id), north).pluck(:id) }
      expect(unread).to include(new_row.id)
      expect(unread).not_to include(kept.id)
      expect(ActsAsTenant.without_tenant { Notification.exists?(kept.id) }).to be(true)
    end

    it 'is not there over a token: the list, its numbers, one conversation, its posts, its read and the inbox' do
      pat = token_for(reader, organisations: [north, south, quiet])

      get '/api/v1/conversations', headers: bearer(pat)
      expect(response).to have_http_status(:ok)
      expect(data.pluck('id')).to include(fresh.id)
      expect(data.pluck('id')).not_to include(old.id)
      expect(meta['total']).to eq(data.size)

      { 'one conversation' => ->(id) { get "/api/v1/conversations/#{id}", headers: bearer(pat) },
        'its posts' => ->(id) { get "/api/v1/conversations/#{id}/posts", headers: bearer(pat) },
        'its read' => lambda { |id|
          post "/api/v1/conversations/#{id}/read", params: { up_to: newest_post(id == old.id ? old : fresh).id }, headers: bearer(pat)
        } }.each do |door, request|
        request.call(fresh.id)
        expect(response).to have_http_status(:ok), "#{door} of the new conversation answered #{response.status}"
        request.call(old.id)
        expect_not_found
      end

      get '/api/v1/notifications', params: { status: 'all' }, headers: bearer(pat)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(row_of(fresh).id)
      expect(response.body).not_to include(row_of(old).id)
    end
  end

  context 'when they are invited into the organisation again' do
    let(:fresh) do
      accept!(invitation(role: in_org(north) { create(:role, organisation: north, title: 'Mitarbeit') }))
      start_conversation(north, title: 'Neues Angebot', body: 'Nach der Rückkehr.')
    end

    before { fresh }

    it_behaves_like 'the old conversation stays closed'
  end

  context 'when they are invited into another conversation' do
    let(:fresh) do
      start_conversation(north, to: [third], title: 'Neues Angebot', body: 'Nach der Rückkehr.').tap do |conversation|
        accept!(invitation(conversation: conversation))
        write(conversation, body: 'Willkommen zurück.')
      end
    end

    before { fresh }

    it_behaves_like 'the old conversation stays closed'
  end

  describe 'the entry the removal wrote' do
    let(:entry) { in_org(north) { ConversationPost.find_by!(conversation_id: old.id, system_event: 'membership_ended') } }

    it 'stands in the conversation as one sentence in German and English, naming the person who left' do
      %w[de en].each do |language|
        User.where(id: author.id).update_all(language_preference: language)
        sign_in User.find(author.id)
        get organisation_conversation_path(north, old)
        expect(response).to have_http_status(:ok)
        sentence = I18n.t('views.organisations.conversations.show.system_entries.membership_ended', name: 'Lea Leserin',
                                                                                                    locale: language)
        expect(Nokogiri::HTML(response.body).css("#conversation_post_#{entry.id}").text.squish).to include(sentence)
      end
    end

    it 'is an entry of the person who left, about that person, holding no text' do
      expect(entry.attributes.slice('kind', 'user_id', 'subject_user_id', 'second_user_id'))
        .to eq('kind' => 'system', 'user_id' => reader.id, 'subject_user_id' => reader.id, 'second_user_id' => nil)
      expect(entry.content).to be_blank
    end

    it 'draws the people again in an answer that brings it, and never the reply field' do
      before_entry = entry.position - 1
      sign_in author
      get timeline_organisation_conversation_path(north, old, after: before_entry, live: 1), headers: stream_headers

      expect(response).to have_http_status(:ok)
      targets = Nokogiri::HTML(response.body).css('turbo-stream').map { |stream| stream['targets'].to_s }
      expect(targets).to include(a_string_ending_with('#conversation_audience'))
      expect(targets.grep(/conversation_composer/)).to be_empty
    end

    it 'is handed out over a token as its system event' do
      get "/api/v1/conversations/#{old.id}/posts", headers: bearer(token_for(author, organisations: [north]))

      expect(response).to have_http_status(:ok)
      expect(data.find { |post| post['id'] == entry.id }).to include('system_event' => 'membership_ended', 'text' => nil)
    end
  end
end
