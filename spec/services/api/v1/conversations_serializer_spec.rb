# frozen_string_literal: true

require 'rails_helper'

# What:  the three shapes of Api::V1::ConversationsSerializer (API 1.18.0): the
#        row of the list, the head of one conversation and a post, key by key.
#        Since 1.27.0 a person carries its picture (Api::V1::PersonRef); these
#        people have none.
# Why:   clients decode these shapes strictly; a key that goes or changes its
#        type breaks them. And the serializer reads nothing itself: it names
#        what the caller got through the read rule, so no row of a table may be
#        asked here.
RSpec.describe Api::V1::ConversationsSerializer do
  let(:organisation) { build_stubbed(:organisation, name: 'Nordwerk Beispiel') }
  let(:ada) { build_stubbed(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:lea) { build_stubbed(:user, first_name: 'Lea', last_name: 'Leserin') }
  let(:at) { Time.utc(2026, 11, 3, 9, 30, 15) }
  let(:last_message) { Conversations::LastMessages::Line.new(text: 'Bis morgen.', author: ada, own: false, created_at: at) }

  let(:person_ref) { Api::V1::PersonRef.with_pictures }

  def stringified(value) = JSON.parse(value.to_json)

  describe '.row' do
    let(:row) do
      Conversations::AcrossOrganisations::Row.new(id: 'c-1', title: 'Angebot Musterprojekt', last_post_at: at, people: [ada, lea],
                                                  organisation: organisation, unread: 2, last_message: last_message)
    end

    it 'names the conversation as the list shows it' do
      expect(stringified(described_class.row(row, person_ref: person_ref))).to eq(
        'id' => 'c-1', 'title' => 'Angebot Musterprojekt',
        'organisation' => { 'id' => organisation.id, 'name' => 'Nordwerk Beispiel' },
        'people' => [{ 'id' => ada.id, 'name' => 'Ada Autorin', 'picture' => nil },
                     { 'id' => lea.id, 'name' => 'Lea Leserin', 'picture' => nil }],
        'last_post_at' => '2026-11-03T09:30:15Z',
        'last_message' => { 'text' => 'Bis morgen.', 'author' => { 'id' => ada.id, 'name' => 'Ada Autorin', 'picture' => nil }, 'own' => false },
        'unread' => 2
      )
    end

    it 'answers null for a title that was not given and for a last message that is none' do
      bare = row.with(title: nil, last_message: nil)

      expect(described_class.row(bare, person_ref: person_ref)).to include(title: nil, last_message: nil)
    end

    it 'answers null for the author of a last message whose account was erased' do
      erased = row.with(last_message: last_message.with(author: nil))

      expect(described_class.row(erased, person_ref: person_ref)[:last_message]).to eq(text: 'Bis morgen.', author: nil, own: false)
    end
  end

  describe '.head' do
    let(:conversation) do
      instance_double(Conversation, id: 'c-1', title: 'Angebot Musterprojekt', people: [ada, lea], last_post_at: at,
                                    last_post_position: 7)
    end
    let(:project) { instance_double(Project, id: 'pr-1', name: 'Kiefernweg') }

    def head(**overrides)
      described_class.head(conversation: conversation, organisation: organisation, project: project, last_message: last_message,
                           unread: 3, read_position: 4, state: 'open', person_ref: person_ref, **overrides)
    end

    it 'names the fields of the list and what only the conversation knows' do
      expect(stringified(head)).to eq(
        'id' => 'c-1', 'title' => 'Angebot Musterprojekt',
        'organisation' => { 'id' => organisation.id, 'name' => 'Nordwerk Beispiel' },
        'people' => [{ 'id' => ada.id, 'name' => 'Ada Autorin', 'picture' => nil },
                     { 'id' => lea.id, 'name' => 'Lea Leserin', 'picture' => nil }],
        'last_post_at' => '2026-11-03T09:30:15Z',
        'last_message' => { 'text' => 'Bis morgen.', 'author' => { 'id' => ada.id, 'name' => 'Ada Autorin', 'picture' => nil }, 'own' => false },
        'unread' => 3, 'project' => { 'id' => project.id, 'name' => 'Kiefernweg' },
        'read_position' => 4, 'last_post_position' => 7, 'state' => 'open'
      )
    end

    it 'holds every key of a row, so a client decodes both with one shape' do
      row = Conversations::AcrossOrganisations::Row.new(id: 'c-1', title: nil, last_post_at: at, people: [], organisation: organisation,
                                                        unread: 0, last_message: nil)

      expect(head.keys).to start_with(*described_class.row(row, person_ref: person_ref).keys)
    end

    it 'answers null for the project the caller did not hand in' do
      expect(head(project: nil)).to include(project: nil)
    end
  end

  describe '.post' do
    def post_double(**attributes)
      instance_double(ConversationPost, id: 'p-1', position: 5, kind: 'message', system_event: nil, user: ada, created_at: at,
                                        system?: false, plain_text_version: 'Preis < 5 & fest.', origin: 'token', **attributes)
    end

    it 'names a message with its plain text and without a key' do
      expect(stringified(described_class.post(post_double, person_ref: person_ref))).to eq(
        'id' => 'p-1', 'position' => 5, 'kind' => 'message', 'system_event' => nil,
        'author' => { 'id' => ada.id, 'name' => 'Ada Autorin', 'picture' => nil }, 'created_at' => '2026-11-03T09:30:15Z',
        'text' => 'Preis < 5 & fest.', 'origin' => 'token'
      )
    end

    it 'names a system entry with its key and without a text' do
      entry = post_double(kind: 'system', system_event: 'participant_added', system?: true)

      expect(described_class.post(entry, person_ref: person_ref)).to include(kind: 'system', system_event: 'participant_added', text: nil)
    end

    it 'answers null for an author whose account was erased' do
      expect(described_class.post(post_double(user: nil), person_ref: person_ref)).to include(author: nil)
    end
  end

  it 'reads no table: every value comes from the caller' do
    code = Rails.root.join('app/services/api/v1/conversations_serializer.rb').readlines.reject { |line| line.strip.start_with?('#') }.join

    expect(code).not_to match(/\b(?:Conversation|ConversationPost|ConversationParticipant|Notification|User|Organisation)\.\w/)
    expect(code).not_to match(/\.(?:where|find|find_by|pluck|joins|includes|exists\?)\b/)
  end
end
