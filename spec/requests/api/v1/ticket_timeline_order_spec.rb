# frozen_string_literal: true

require 'rails_helper'

# API 1.24.0: the answer of one ticket names the order its reader chose for a
# ticket's timeline on the web (preferences, tickets, timeline order), so a
# client shows the comments the same way. Both doors (the id and the number),
# with and without pages of comments. The rule is User::PreferenceStore's:
# only the reversed order reads newest first, every other value oldest first.
# The order is the reader's own: the author of the ticket and its comments
# always stores the opposite. `data` and `permissions` do not depend on it, and
# a write's answer does not carry it.
RSpec.describe 'REST ticket timeline order', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:role) { create(:role, organisation: organisation) }
  let(:project) { create(:project, organisation: organisation) }

  let(:reader) do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        user = create(:user)
        create(:membership, user: user, organisation: organisation, role: role, active: true)
        create(:project_permission, user: user, project: project, tickets_access: 'read_only')
        user
      end
    end
  end

  # Another member wrote the ticket and every comment.
  let(:author) do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        user = create(:user)
        create(:membership, user: user, organisation: organisation, role: role, active: true)
        create(:project_permission, user: user, project: project, tickets_access: 'read_write')
        user
      end
    end
  end

  let(:ticket) { create(:ticket, project: project, organisation: organisation, creator: author) }

  let!(:posts) do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        Projects::DefaultAttributeService.new(project).call
        base = 2.hours.ago
        Array.new(3) do |i|
          create(:post, ticket: ticket, organisation: organisation, user: author, content: "Comment #{i}",
                        create_embeddings: false, created_at: base + i.minutes)
        end
      end
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  # Stores the reader's preference as the preferences form does, or removes it,
  # and the opposite one for the author.
  def prefer(direction)
    Prosopite.pause do
      store(reader, direction)
      store(author, direction == 'reverse' ? 'chronological' : 'reverse')
    end
  end

  def store(user, direction)
    stored = (user.reload.preferences || {}).except('post_direction')
    stored['post_direction'] = direction unless direction.nil?
    user.update_columns(preferences: stored)
  end

  def token
    @token ||= Prosopite.pause { create(:personal_access_token, user: reader, organisations: [organisation]).token }
  end

  def get_json(path, params = {})
    get path, params: params, headers: { 'Authorization' => "Bearer #{token}" }
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  let(:paged) { { posts_page: '1', posts_per_page: '50', posts_order: 'newest' } }
  let(:doors) do
    { 'the id' => "/api/v1/tickets/#{ticket.id}",
      'the number' => "/api/v1/projects/#{project.id}/tickets/number/#{ticket.number}" }
  end

  {
    'reverse' => 'newest_first',
    'chronological' => 'oldest_first',
    nil => 'oldest_first',
    '' => 'oldest_first',
    'sideways' => 'oldest_first'
  }.each do |stored, expected|
    context "when the reader's stored timeline order is #{stored.inspect}" do
      before { prefer(stored) }

      ['the id', 'the number'].each do |door|
        it "answers #{expected} through #{door}, with pages" do
          body = get_json(doors.fetch(door), paged)
          expect(body.keys).to eq(%w[data permissions preferences])
          expect(body['preferences']).to eq('timeline_order' => expected)
          expect(body.dig('data', 'posts_order')).to eq('newest')
        end

        it "answers #{expected} through #{door}, without pages" do
          body = get_json(doors.fetch(door))
          expect(body.keys).to eq(%w[data permissions preferences])
          expect(body['preferences']).to eq('timeline_order' => expected)
        end
      end
    end
  end

  describe 'what the order does not change' do
    # The counter-test of the contexts above: the same ticket read by the
    # same reader under both orders differs in `preferences` alone.
    it 'leaves data and permissions as they are, with pages' do
      prefer('reverse')
      newest = Prosopite.pause { get_json(doors.fetch('the id'), paged) }
      prefer('chronological')
      oldest = Prosopite.pause { get_json(doors.fetch('the id'), paged) }

      expect(newest['preferences']).to eq('timeline_order' => 'newest_first')
      expect(oldest['preferences']).to eq('timeline_order' => 'oldest_first')
      expect(newest['data']).to eq(oldest['data'])
      expect(newest['permissions']).to eq(oldest['permissions'])
      expect(newest.dig('data', 'posts').map { |post| post['id'] })
        .to eq(posts.reverse.map(&:id))
    end

    it 'leaves data and permissions as they are, without pages' do
      prefer('reverse')
      newest = Prosopite.pause { get_json(doors.fetch('the number')) }
      prefer(nil)
      oldest = Prosopite.pause { get_json(doors.fetch('the number')) }

      expect(newest['preferences']).to eq('timeline_order' => 'newest_first')
      expect(oldest['preferences']).to eq('timeline_order' => 'oldest_first')
      expect(newest['data']).to eq(oldest['data'])
      expect(newest['permissions']).to eq(oldest['permissions'])
    end

    it "leaves preferences out of the ticket's activities" do
      prefer('reverse')

      expect(get_json("/api/v1/tickets/#{ticket.id}/activities").keys).to eq(%w[data meta])
    end
  end

  describe "a write's answer" do
    # The author writes with a token that may write and has chosen newest first;
    # neither the new ticket nor the changed one names an order.
    def write_headers
      @write_headers ||= Prosopite.pause do
        token = create(:personal_access_token, user: author, organisations: [organisation], read_only: false).token
        { 'Authorization' => "Bearer #{token}" }
      end
    end

    before { prefer('chronological') }

    it 'leaves preferences out when a ticket is created' do
      post "/api/v1/projects/#{project.id}/tickets", params: { ticket: { title: 'New ticket' } }, headers: write_headers

      expect(response).to have_http_status(:created)
      expect(response.parsed_body.keys).to eq(%w[data permissions])
    end

    it 'leaves preferences out when a ticket is changed' do
      patch "/api/v1/tickets/#{ticket.id}", params: { ticket: { status: 'in_progress' } }, headers: write_headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.keys).to eq(%w[data])
    end
  end
end
