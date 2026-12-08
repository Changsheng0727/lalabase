# frozen_string_literal: true

require 'rails_helper'

# What:  Tickets::EmbeddedFiles names the files embedded in one rich text, one entry
#        per file with the sgids of its nodes, and only the files Rails attached to
#        that text.
# Type:  Service spec (2026-12-08).
# Why:   GET /api/v1/tickets/:id/attachments?include_embeds=true signs a download for
#        every entry, and a client finds the nodes of an entry by the sgids. So an
#        entry must be a file of THIS text, its sgids the strings the text holds, and
#        a file one entry, as the row's id is the entry's attachment.
RSpec.describe Tickets::EmbeddedFiles, :ci_guard do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:png) { Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==') }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  around do |example|
    verifier = SignedGlobalID.verifier
    example.run
  ensure
    SignedGlobalID.verifier = verifier
  end

  def png_blob(name = 'shot.png')
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(png), filename: name, content_type: 'image/png')
  end

  def node(sgid) = %(<action-text-attachment sgid="#{sgid}"></action-text-attachment>)

  def ticket_with(html)
    create(:ticket, project: project, organisation: organisation, content: html)
  end

  def entries(record) = described_class.call(rich_text: record.reload.rich_text_content)

  # Past the model, as a restored dump or an old writer would leave it: the body
  # changes, the embeds Rails keeps beside it do not.
  def write_body(record, html)
    record.rich_text_content.update_column(:body, html)
  end

  it 'lists the files in the order of the text, each with the sgid of its node' do
    first = png_blob('first.png')
    second = png_blob('second.png')
    ticket = ticket_with("<p>a</p>#{node(second.attachable_sgid)}<p>b</p>#{node(first.attachable_sgid)}")

    expect(entries(ticket).map { |entry| [entry.blob.filename.to_s, entry.sgid] })
      .to eq([['second.png', second.attachable_sgid], ['first.png', first.attachable_sgid]])
    expect(entries(ticket).map(&:attachment)).to all(have_attributes(name: 'embeds', record_type: 'ActionText::RichText'))
  end

  it 'lists a file placed twice once' do
    blob = png_blob
    ticket = ticket_with("#{node(blob.attachable_sgid)}<p>again</p>#{node(blob.attachable_sgid)}")

    expect(entries(ticket).map(&:sgids)).to eq([[blob.attachable_sgid]])
    expect(entries(ticket).map(&:sgid)).to eq([blob.attachable_sgid])
  end

  # A node stored under the Marshal serializer and one inserted since then name the
  # same file under two strings. One entry, so the API's row id stays unique, and
  # both strings, so the client finds both nodes.
  it 'lists a file whose nodes carry two sgids once, with both in the order of the text' do
    blob = png_blob
    other = png_blob('other.png')
    older = blob.to_sgid(for: ActionText::Attachable::LOCATOR_NAME, expires_in: 10.years).to_s
    ticket = ticket_with("#{node(older)}#{node(other.attachable_sgid)}<p>again</p>#{node(blob.attachable_sgid)}")

    listed = entries(ticket)

    expect(listed.map { |entry| [entry.blob.filename.to_s, entry.sgids] })
      .to eq([['shot.png', [older, blob.attachable_sgid]], ['other.png', [other.attachable_sgid]]])
    expect(listed.first.sgid).to eq(older)
    expect(listed.map { |entry| entry.attachment.id }.uniq.size).to eq(2)
  end

  it "hands back the node's own sgid, not a freshly signed one" do
    blob = png_blob
    stored = blob.to_sgid(for: ActionText::Attachable::LOCATOR_NAME, expires_in: 10.years).to_s
    expect(stored).not_to eq(blob.attachable_sgid)

    expect(entries(ticket_with(node(stored))).map(&:sgid)).to eq([stored])
  end

  it 'has nothing for a text without a file, and for no text' do
    expect(entries(ticket_with('<p>words only</p>'))).to eq([])
    expect(described_class.call(rich_text: nil)).to eq([])
  end

  # Most comments hold no file. The caller preloads the attachments, so such a
  # text is answered from them alone: its body is neither parsed nor serialised
  # (2,000 comments were 2,000 Nokogiri parses per call of the API's list).
  # Reading `body` is the parse, and a rich text hands `nil?` and `blank?` to it.
  it 'does not read the body of a text without a file' do
    rich_text = ticket_with('<p>words only</p>').reload.rich_text_content
    allow(rich_text).to receive(:body).and_call_original

    expect(described_class.call(rich_text: rich_text)).to eq([])
    expect(rich_text).not_to have_received(:body)
  end

  # Past the model: the attachment stays while the body is gone.
  it 'has nothing for a text whose body is gone while a file is still attached' do
    ticket = ticket_with(node(png_blob.attachable_sgid))
    write_body(ticket, nil)

    expect(entries(ticket)).to eq([])
  end

  # One entry per file of ONE text: the same file in two texts is an entry of
  # each, with the same sgid and an attachment of its own.
  it 'lists a file that two texts hold under each' do
    blob = png_blob
    first = ticket_with(node(blob.attachable_sgid))
    second = ticket_with("<p>copied</p>#{node(blob.attachable_sgid)}")

    listed = Prosopite.pause { [first, second].map { |ticket| entries(ticket) } }

    expect(listed.map { |found| found.map(&:sgids) }).to eq([[[blob.attachable_sgid]], [[blob.attachable_sgid]]])
    expect(listed.map { |found| found.first.attachment.id }.uniq.size).to eq(2)
  end

  it 'leaves out a node whose file is attached to another text only' do
    foreign = png_blob('foreign.png')
    ticket_with(node(foreign.attachable_sgid))
    own = png_blob('own.png')
    ticket = ticket_with(node(own.attachable_sgid))
    write_body(ticket, "#{node(foreign.attachable_sgid)}#{node(own.attachable_sgid)}")

    expect(entries(ticket).map { |entry| entry.blob.filename.to_s }).to eq(['own.png'])
  end

  it 'leaves out a node that names something other than a file' do
    blob = png_blob
    ticket = ticket_with(node(blob.attachable_sgid))
    other = ticket.to_sgid(for: ActionText::Attachable::LOCATOR_NAME, expires_in: nil).to_s
    write_body(ticket, "#{node(other)}#{node('not-a-sgid')}<action-text-attachment></action-text-attachment>")

    expect(entries(ticket)).to eq([])
  end

  it 'leaves out a node signed with a previous secret_key_base' do
    blob = png_blob
    ticket = ticket_with(node(blob.attachable_sgid))
    key = ActiveSupport::KeyGenerator.new('a-rotated-secret-key-base' * 4, iterations: 1000)
                                     .generate_key('signed_global_ids')
    SignedGlobalID.verifier = GlobalID::Verifier.new(key)

    expect(entries(ticket)).to eq([])
  end
end
