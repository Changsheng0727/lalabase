# frozen_string_literal: true

require 'rails_helper'

# What: the picture of a person in REST (API 1.27.0, Api::V1::PersonRef) on the ticket
#   doors: the list, one ticket, one comment, the activities; its address and its version.
# Why: a client shows the picture the web shows and keeps it by version. Each picture of
#   one slot has one address, or a list asks the proxy once per row and Rack::Attack's
#   requests/ip answers the list itself with 429 (CLAUDE.md, "Signed Active Storage URLs
#   in Lists"); the list loads the pictures in one go (Prosopite watches every request);
#   the address opens without a session or a token; and the MCP tools, which share the
#   ticket's serializer, hand no address to an AI provider.
#   The other doors (conversations, recipients, notifications, the directory, the people
#   page) are held in their own specs.
RSpec.describe 'API V1 person pictures', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:admin_role) { Prosopite.pause { ActsAsTenant.with_tenant(organisation) { create(:admin_role, organisation: organisation) } } }
  let(:reader) { member(admin_role) }
  let(:pia) { give_picture(member(admin_role)) }
  let(:max) { give_picture(member(admin_role)) }
  let(:ole) { member(admin_role) }

  let!(:first) { ticket_of(creator: pia, assignees: [pia, ole]) }
  let!(:second) { ticket_of(creator: max, assignees: [max, pia]) }
  let!(:comments) { [comment(first, by: pia), comment(first, by: ole), comment(first, by: max)] }

  after { ActsAsTenant.current_tenant = nil }

  def member(role)
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        create(:user).tap { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
      end
    end
  end

  def ticket_of(creator:, assignees:)
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        create(:ticket, project: project, organisation: organisation, creator: creator, assignees: assignees)
      end
    end
  end

  def comment(ticket, by:)
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        create(:post, ticket: ticket, organisation: organisation, user: by, content: 'Kommentar', create_embeddings: false)
      end
    end
  end

  let(:token) { Prosopite.pause { create(:personal_access_token, user: reader, organisations: [organisation]).token } }

  def get_json(path)
    get path, headers: { 'Authorization' => "Bearer #{token}" }
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def list = get_json("/api/v1/projects/#{project.id}/tickets")['data']

  def mcp_answer(tool, **args)
    ActsAsTenant.with_tenant(organisation) do
      context = Lalabase::Tools::Context.new(actor: reader, organisation: organisation, project: project)
      JSON.parse(Lalabase::Tools.const_get(tool).execute(args: args, context: context).content)
    end
  end

  def person(entries, user) = entries.find { |entry| entry['id'] == user.id }

  describe 'the ticket list' do
    it 'names the picture of every creator and assignee, null for a person without one' do
      rows = list.index_by { |row| row['id'] }

      expect_picture_of(rows[first.id]['creator']['picture'], pia)
      expect_picture_of(person(rows[first.id]['assignees'], pia)['picture'], pia)
      expect(person(rows[first.id]['assignees'], ole)).to eq('id' => ole.id, 'name' => ole.display_name, 'picture' => nil)
      expect_picture_of(rows[second.id]['creator']['picture'], max)
      expect_picture_of(person(rows[second.id]['assignees'], pia)['picture'], pia)
    end

    it 'gives one picture one address in every row of a slot, and keeps its version in the next slot' do
      slot = ActiveStorage.urls_expire_in.to_i
      start = Time.at(Time.current.to_i - (Time.current.to_i % slot) + slot).utc

      addresses = Prosopite.pause do
        [start + 1.second, start + slot - 1.second, start + slot + 1.second].map do |moment|
          travel_to(moment) do
            list.flat_map { |row| [row['creator'], *row['assignees']] }
                .select { |entry| entry['id'] == pia.id }.map { |entry| entry['picture'] }
          end
        end
      end

      in_slot, late_in_slot, next_slot = addresses
      expect(in_slot.size).to eq(3)
      expect((in_slot + late_in_slot).pluck('url').uniq.size).to eq(1)
      expect(next_slot.pluck('url').uniq).not_to eq(in_slot.pluck('url').uniq)
      expect((in_slot + next_slot).pluck('version').uniq).to eq([version_of(pia)])
    end
  end

  describe 'one ticket' do
    it 'names the pictures of its creator, its assignees and the authors of its comments' do
      data = get_json("/api/v1/tickets/#{first.id}")['data']

      expect_picture_of(data['creator']['picture'], pia)
      expect(person(data['assignees'], ole)['picture']).to be_nil
      authors = data['posts'].map { |post| post['author'] }
      expect_picture_of(person(authors, pia)['picture'], pia)
      expect_picture_of(person(authors, max)['picture'], max)
      expect(person(authors, ole)['picture']).to be_nil
    end

    it 'names the picture of the author of one comment, as the ticket lists it' do
      listed = get_json("/api/v1/tickets/#{first.id}")['data']['posts'].find { |post| post['id'] == comments.first.id }

      data = get_json("/api/v1/tickets/#{first.id}/posts/#{comments.first.id}")['data']

      expect(data['author']).to eq(listed['author'])
      expect_picture_of(data['author']['picture'], pia)
    end

    it 'names the picture of the actor of each activity' do
      Prosopite.pause do
        ActsAsTenant.with_tenant(organisation) do
          [pia, ole, max].each { |actor| create(:activity, trackable: first, organisation: organisation, actor: actor) }
        end
      end

      actors = get_json("/api/v1/tickets/#{first.id}/activities")['data'].map { |activity| activity['actor'] }

      expect_picture_of(person(actors, pia)['picture'], pia)
      expect_picture_of(person(actors, max)['picture'], max)
      expect(person(actors, ole)['picture']).to be_nil
    end
  end

  describe 'the bookings of a ticket' do
    def booking(by:)
      Prosopite.pause do
        ActsAsTenant.with_tenant(organisation) do
          create(:time_session, ticket: first, project: project, organisation: organisation, creator: by)
        end
      end
    end

    it 'names the picture of the creator of every booking, and of a new one' do
      [pia, ole, max].each { |creator| booking(by: creator) }

      creators = get_json("/api/v1/tickets/#{first.id}/time_sessions")['data'].map { |row| row['creator'] }

      expect_picture_of(person(creators, pia)['picture'], pia)
      expect_picture_of(person(creators, max)['picture'], max)
      expect(person(creators, ole)['picture']).to be_nil

      writer = Prosopite.pause do
        give_picture(reader)
        create(:personal_access_token, user: reader, organisations: [organisation], read_only: false).token
      end
      post "/api/v1/tickets/#{first.id}/time_sessions",
           params: { time_session: { duration_minutes: 30 } }, headers: { 'Authorization' => "Bearer #{writer}" }
      expect(response).to have_http_status(:created)
      expect_picture_of(response.parsed_body['data']['creator']['picture'], reader)
    end
  end

  describe 'the address' do
    it 'opens the picture without a session and without a token' do
      url = list.first['creator']['picture']['url']

      get url

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('image/png')
    end

    it 'gets a new version with a new picture, and none without one' do
      before = version_of(pia)
      Prosopite.pause do
        pia.avatar.attach(io: Rails.root.join('spec/fixtures/files/avatar_quadrants.png').open, filename: 'avatar.png',
                          content_type: 'image/png')
        pia.save!
      end

      expect(version_of(pia.reload)).not_to eq(before)
      expect(person(list.flat_map { |row| row['assignees'] }, pia)['picture']['version']).to eq(version_of(pia))

      Prosopite.pause { pia.avatar.purge }
      expect(list.find { |row| row['id'] == first.id }['creator']['picture']).to be_nil
    end
  end

  describe 'the MCP tools' do
    it 'name the same people without a picture' do
      listed = mcp_answer(:ListTickets)
      one = mcp_answer(:GetTicket, ticket_id: first.id)

      expect(pictures_in(listed)).to be_empty
      expect(pictures_in(one)).to be_empty
      expect(one['creator']).to eq('id' => pia.id, 'name' => pia.display_name)
    end
  end
end
