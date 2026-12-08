# frozen_string_literal: true

# The files embedded in one rich text (a ticket's description, a comment), each
# with the sgid its node carries in that text. For a client that draws the text
# itself from description_html or body_html and cannot open an image there: the
# stored node has no url (RichTextEmbedGuard strips it), so
# GET /api/v1/tickets/:id/attachments?include_embeds=true hands out a signed one
# per file, and the client finds the node by the sgid.
#
#   node in the body ──sgid verifies with the current key──▶ names a blob
#                    ──that blob is attached to THIS text (embeds)──▶ one entry
#
# The sgid is the node's own string and never a fresh `attachable_sgid`: a text
# stored under the Marshal serializer still resolves (json_allow_marshal) while
# a newly signed sgid of the same blob reads differently, and the client would
# find no node for it.
#
# A node alone proves nothing about this text: only a blob Rails attached to it
# is listed, so a node pasted with the sgid of another text's file gets no
# signed address here. A node whose sgid no longer verifies (stored before a
# secret_key_base rotation, RichTextSgidResign repairs it) has no entry, as the
# web shows no image for it.
#
# No query per node: the sgid is parsed, never located. A caller with many texts
# preloads `embeds_attachments: :blob` (with_rich_text_content_and_embeds) and
# this reads no row; for a single text it reads the attachments with their blobs
# once.
#
# Entry point: call
module Tickets
  class EmbeddedFiles
    Entry = Struct.new(:attachment, :blob, :sgid, keyword_init: true)

    BLOB_MODEL = 'ActiveStorage::Blob'

    # @param rich_text [ActionText::RichText, nil]
    # @return [Array<Entry>] in the order of the text, a file placed twice once
    def self.call(rich_text:) = new(rich_text: rich_text).call

    def initialize(rich_text:)
      @rich_text = rich_text
    end

    def call
      return [] if @rich_text.nil? || @rich_text.body.blank?

      attached = attachments.index_by { |attachment| attachment.blob_id.to_s }
      return [] if attached.empty?

      node_sgids.filter_map do |sgid|
        attachment = attached[blob_id_of(sgid)]
        attachment && Entry.new(attachment: attachment, blob: attachment.blob, sgid: sgid)
      end
    end

    private

    def attachments
      association = @rich_text.embeds_attachments
      association.loaded? ? association : association.includes(:blob)
    end

    def node_sgids
      @rich_text.body.fragment.find_all(ActionText::Attachment.tag_name)
                .filter_map { |node| node['sgid'].presence }.uniq
    end

    # nil for a sgid that does not verify or names something else (a wiki mention).
    def blob_id_of(sgid)
      gid = SignedGlobalID.parse(sgid, for: ActionText::Attachable::LOCATOR_NAME)
      gid.model_id.to_s if gid&.model_name == BLOB_MODEL
    end
  end
end
