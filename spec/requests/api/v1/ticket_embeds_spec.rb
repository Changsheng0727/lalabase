# frozen_string_literal: true

require 'rails_helper'

# What:  GET /api/v1/tickets/:id/attachments?include_embeds=true also lists the files
#        embedded in the description and in the comments the reader may read, one row
#        per file with embed_sgid and embed_sgids, the sgids of its nodes in
#        description_html or body_html, and every row with url_expires_at.
# Type:  Request spec (API 1.21.0, capability tickets.embeds, 2026-12-08).
# Why:   A client that draws the text itself has no address for an image in it: the
#        stored node carries no url. Each row signs a download that needs no
#        session, so a row listed here is a file handed out: the embedded file of a
#        private comment only to the readers of that comment (Post.readable_by), and
#        never a file that is not attached to a text of this ticket. A client keys
#        the rows by id and draws them longer than a download takes, so a file is one
#        row and every row says when its url stops opening the file. Without the
#        switch the answer stays what it was, for the clients that list files.
RSpec.describe 'API ticket attachments with embedded files', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:author) { create(:user) }
  let(:addressee) { create(:user) }
  let(:stranger) { create(:user) }
  let(:png) { Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==') }

  def png_blob(name)
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(png), filename: name, content_type: 'image/png')
  end

  def node(blob) = node_with(blob.attachable_sgid)
  def node_with(sgid) = %(<action-text-attachment sgid="#{sgid}"></action-text-attachment>)

  def comment(name, **attributes)
    blob = png_blob(name)
    create(:post, ticket: world[:ticket], organisation: organisation, user: author, create_embeddings: false,
                  content: "<p>see</p>#{node(blob)}", **attributes)
  end

  # One ticket with two images in its description and a file attached, a public
  # comment with an image and a file, a second public comment with an image, and
  # a private comment with an image.
  let(:world) do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        [author, addressee, stranger].each do |user|
          create(:membership, user: user, organisation: organisation)
          create(:project_permission, user: user, project: project, tickets_access: :read_write)
        end
        ticket = create(:ticket, project: project, organisation: organisation, creator: author,
                                 content: "<p>steps</p>#{node(png_blob('description.png'))}#{node(png_blob('result.png'))}")
        create(:ticket_document, ticket: ticket, organisation: organisation)
        { ticket: ticket }
      end
    end
  end

  let(:comments) do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        open = comment('public.png')
        create(:post_document, post: open, organisation: organisation)
        { public: open, second: comment('second.png'),
          private: comment('private.png', is_private: true, visible_to_user: addressee) }
      end
    end
  end

  before { comments }

  def ticket = world[:ticket]

  def headers_for(user)
    token = Prosopite.pause { create(:personal_access_token, user: user, organisations: [organisation], read_only: true) }
    { 'Authorization' => "Bearer #{token.token}" }
  end

  def rows(user, **params)
    get "/api/v1/tickets/#{ticket.id}/attachments", params: params, headers: headers_for(user)
    expect(response).to have_http_status(:ok)
    response.parsed_body['data']
  end

  def embeds(user) = rows(user, include_embeds: 'true').select { |row| row['embed_sgid'] }

  def sgids_in(html)
    Nokogiri::HTML.fragment(html).css('action-text-attachment').pluck('sgid')
  end

  it 'answers as before without the switch, and for include_embeds=false' do
    plain = rows(author)

    expect(plain.pluck('attached_to', 'parent_id')).to contain_exactly(['ticket', nil], ['post', comments[:public].id])
    expect(plain).to all(satisfy { |row| (row.keys & %w[embed_sgid embed_sgids url_expires_at]).empty? })
    expect(rows(author, include_embeds: 'false').map(&:keys)).to eq(plain.map(&:keys))
  end

  it 'lists the embedded files beside the attached ones, which name embed_sgid and embed_sgids as null' do
    listed = rows(author, include_embeds: 'true')

    expect(listed).to all(include('embed_sgid', 'embed_sgids', 'url_expires_at'))
    expect(listed.reject { |row| row['embed_sgid'] }.pluck('attached_to', 'parent_id', 'embed_sgids'))
      .to contain_exactly(['ticket', nil, nil], ['post', comments[:public].id, nil])
    expect(listed.select { |row| row['embed_sgid'] }).to all(satisfy { |row| row['embed_sgids'] == [row['embed_sgid']] })
    expect(listed.select { |row| row['embed_sgid'] }.pluck('attached_to', 'parent_id', 'filename', 'content_type'))
      .to contain_exactly(['ticket', nil, 'description.png', 'image/png'],
                          ['ticket', nil, 'result.png', 'image/png'],
                          ['post', comments[:public].id, 'public.png', 'image/png'],
                          ['post', comments[:second].id, 'second.png', 'image/png'],
                          ['post', comments[:private].id, 'private.png', 'image/png'])
    expect(listed.pluck('id').uniq.size).to eq(listed.size)
  end

  it 'names each embedded file by the sgid its node carries in the served text' do
    get "/api/v1/tickets/#{ticket.id}", headers: headers_for(author)
    served = response.parsed_body['data']
    in_text = { [nil, 'ticket'] => sgids_in(served['description_html']) }
    served['posts'].each { |post| in_text[[post['id'], 'post']] = sgids_in(post['body_html']) }

    listed = embeds(author)

    expect(listed.group_by { |row| [row['parent_id'], row['attached_to']] }.transform_values { |list| list.pluck('embed_sgid') })
      .to eq(in_text)
    expect(listed.size).to eq(5)
  end

  # The web shows both nodes; under one row per node the list held the same id
  # twice, and a client keying the rows by id lost one of them.
  it 'lists a file whose nodes carry two sgids once, with both sgids' do
    blob, result = Prosopite.pause { %w[description.png result.png].map { |name| ticket.rich_text_content.embeds.blobs.find_by!(filename: name) } }
    older = blob.to_sgid(for: ActionText::Attachable::LOCATOR_NAME, expires_in: 10.years).to_s
    # As a text stored long ago and edited since would hold it: the body changes, the
    # embeds Rails keeps beside it already hold the file.
    ticket.rich_text_content.update_column(:body, "<p>steps</p>#{node(blob)}#{node(result)}<p>again</p>#{node_with(older)}")

    listed = rows(author, include_embeds: 'true')
    row = listed.find { |entry| entry['filename'] == 'description.png' }

    expect(listed.pluck('id').uniq.size).to eq(listed.size)
    expect(listed.count { |entry| entry['filename'] == 'description.png' }).to eq(1)
    expect(row['embed_sgids']).to eq([blob.attachable_sgid, older])
    expect(row['embed_sgid']).to eq(blob.attachable_sgid)
    get "/api/v1/tickets/#{ticket.id}", headers: headers_for(author)
    expect(sgids_in(response.parsed_body.dig('data', 'description_html'))).to include(*row['embed_sgids'])
  end

  it 'signs a download that needs no token' do
    row = embeds(author).find { |entry| entry['filename'] == 'description.png' }

    get URI.parse(row['url']).request_uri

    expect(response).to have_http_status(:ok)
    expect(response.body.b).to eq(png.b)
  end

  it 'names when the signed url stops opening the file, on every row' do
    headers = headers_for(author)
    listed = freeze_time do
      get "/api/v1/tickets/#{ticket.id}/attachments", params: { include_embeds: 'true' }, headers: headers
      response.parsed_body['data']
    end
    expires_at = Time.iso8601(listed.first['url_expires_at'])
    path = URI.parse(listed.find { |entry| entry['filename'] == 'description.png' }['url']).request_uri

    expect(listed.pluck('url_expires_at').uniq).to eq([listed.first['url_expires_at']])
    expect(expires_at).to be_within(1.minute).of(5.minutes.from_now)
    travel_to(expires_at - 1.second) { get path }
    expect(response).to have_http_status(:ok)
    travel_to(expires_at + 1.second) { get path }
    expect(response).not_to have_http_status(:ok)
  end

  it 'leaves out the embedded file of a private comment for a reader who may not read it' do
    expect(embeds(stranger).pluck('filename')).to contain_exactly('description.png', 'result.png', 'public.png', 'second.png')
    expect(embeds(addressee).pluck('filename')).to include('private.png')
  end

  it 'signs no file that is not attached to the text holding its node' do
    foreign = Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        blob = png_blob('foreign.png')
        create(:ticket, project: project, organisation: organisation, creator: author, content: node(blob))
        comments[:public].rich_text_content.update_column(:body, "#{node(blob)}<p>pasted past the model</p>")
        blob
      end
    end

    listed = embeds(author)

    expect(listed.pluck('filename')).not_to include('foreign.png')
    expect(listed.pluck('embed_sgid')).not_to include(foreign.attachable_sgid)
  end

  # Like the ticket view's switches in the same controller: the key switches, also
  # without a value, and true or false count trimmed and in any case.
  it 'reads the switch without a value, trimmed and in any case' do
    headers = headers_for(author)
    embedded = lambda do |query|
      get "/api/v1/tickets/#{ticket.id}/attachments?#{query}", headers: headers
      expect(response).to have_http_status(:ok), query
      response.parsed_body['data'].count { |row| row['embed_sgid'] }
    end

    # One request per spelling; the token lookup repeats per request, not per row.
    Prosopite.pause do
      %w[include_embeds include_embeds= include_embeds=TRUE include_embeds=+True+].each do |query|
        expect(embedded.call(query)).to eq(5), query
      end
      %w[include_embeds=FALSE include_embeds=+false+].each do |query|
        expect(embedded.call(query)).to eq(0), query
      end
    end
  end

  it 'refuses a switch it cannot read, before the ticket is looked up' do
    headers = headers_for(author)

    paths = ["/api/v1/tickets/#{ticket.id}/attachments", "/api/v1/tickets/#{SecureRandom.uuid}/attachments"]
    queries = ['include_embeds=yes', 'include_embeds=1', 'include_embeds[]=true', 'include_embeds[a]=true']
    # One request per spelling; the token lookup repeats per request, not per row.
    Prosopite.pause do
      paths.product(queries).each do |path, query|
        get "#{path}?#{query}", headers: headers

        expect(response).to have_http_status(:unprocessable_content), "#{path}?#{query}"
        expect(response.parsed_body).to include('code' => 'invalid_input')
      end
    end
  end
end
