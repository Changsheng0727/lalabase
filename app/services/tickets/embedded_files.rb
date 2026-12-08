# frozen_string_literal: true

# The files embedded in one rich text (a ticket's description, a comment), each
# with the sgids its nodes carry in that text. For a client that draws the text
# itself from description_html or body_html and cannot open an image there: the
# stored node has no url (RichTextEmbedGuard strips it), so
# GET /api/v1/tickets/:id/attachments?include_embeds=true hands out a signed one
# per file, and the client finds the nodes by their sgids.
#
#   node in the body ──sgid verifies with the current key──▶ names a blob
#                    ──that blob is attached to THIS text (embeds)──▶ its entry
#
# One entry per FILE, not per node: the entry's attachment id is the row's `id`
# in the API, and a client keys rows by it. A file placed twice is one entry
# whose `sgids` name every string its nodes carry, in the order of the text.
# Mostly that is one string, as Rails signs a blob's attachable_sgid the same way
# each time. Two when nodes of different ages name the same file: one stored
# under the Marshal serializer and one inserted since then, or one signed with
# a rotated key that still verifies.
#
# A sgid is the node's own string and never a fresh `attachable_sgid`: a text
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
# once. The attachments are asked first: a text without a file, which is most
# comments, costs no parse of its body.
#
# One entry per file of ONE text. The same file in two texts (an image copied
# from the description into a comment keeps its sgid, and RichTextEmbedGuard
# allows a blob in several texts of an organisation) is an entry of each, with
# equal sgids and its own attachment.
#
# Entry point: call
module Tickets
  class EmbeddedFiles
    # sgids: every sgid the file's nodes carry in the text, in order, never empty.
    Entry = Struct.new(:attachment, :blob, :sgids, keyword_init: true) do
      # The sgid of the file's first node.
      def sgid = sgids.first
    end

    BLOB_MODEL = 'ActiveStorage::Blob'

    # @param rich_text [ActionText::RichText, nil]
    # @return [Array<Entry>] one per file, in the order of its first node in the text
    def self.call(rich_text:) = new(rich_text: rich_text).call

    def initialize(rich_text:)
      @rich_text = rich_text
    end

    def call
      # Not `nil?` or `blank?`: a rich text hands both to its body, and reading
      # the body is what parses it.
      return [] if @rich_text.equal?(nil)

      attached = attachments.index_by { |attachment| attachment.blob_id.to_s }
      return [] if attached.empty?

      sgids_by_attachment = node_sgids.each_with_object({}) do |sgid, found|
        attachment = attached[blob_id_of(sgid)]
        (found[attachment] ||= []) << sgid if attachment
      end
      sgids_by_attachment.map do |attachment, sgids|
        Entry.new(attachment: attachment, blob: attachment.blob, sgids: sgids)
      end
    end

    private

    def attachments
      association = @rich_text.embeds_attachments
      association.loaded? ? association : association.includes(:blob)
    end

    def node_sgids
      body = @rich_text.body
      return [] if body.nil?

      body.fragment.find_all(ActionText::Attachment.tag_name)
          .filter_map { |node| node['sgid'].presence }.uniq
    end

    # nil for a sgid that does not verify or names something else (a wiki mention).
    def blob_id_of(sgid)
      gid = SignedGlobalID.parse(sgid, for: ActionText::Attachable::LOCATOR_NAME)
      gid.model_id.to_s if gid&.model_name == BLOB_MODEL
    end
  end
end
