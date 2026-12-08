# frozen_string_literal: true

# The conversations of a person as ONE list, across the organisations in which
# conversations are on: the read of the page above the organisations
# (GET /conversations, AllConversationsController).
# Entry point: call
#
# * Stays inside the tenant, as Conversations::Locate and People::AcrossOrganisations
#   do: it walks the organisations of Conversations.organisations_for (the person's
#   active organisations in which conversations are on) and reads each of them under
#   ActsAsTenant.with_tenant, through the read rule (Conversation.visible_to). No query
#   reads across organisations, and the tenant is lifted nowhere.
# * An organisation that is off contributes nothing and is not named: not in a row and
#   not among #organisations (the options of the filter). Which organisations are on is
#   asked here, of the one owner of that question; a caller hands none in.
# * Keys first. The newest post decides the order, whatever organisation it is in, so
#   the page is cut after the merge: per organisation one count and the keys (id and
#   last_post_at) of at most the rows up to the end of the page asked for, merged and
#   cut in memory. Only the conversations of the page are loaded then, in a second pass,
#   again under the tenant of each organisation: with their people, the person's unread
#   count and the newest message. A page deep in a long list reads that many keys per
#   organisation; nothing else grows with the list.
# * The order is the list's of one organisation: last_post_at, then id, both newest
#   first. The id decides between two conversations of one instant, the same way on
#   every page.
# * Plain values leave, as from People::AcrossOrganisations: a Row holds what a list names
#   of a conversation (its id, title, time and people) and no Conversation. The page above
#   the organisations draws its rows without a tenant, and there even a preloaded list of
#   participants cannot be read from the record: Rails builds the reader of a has_many
#   through the default scope of its class, which asks for the tenant. The people are
#   accounts (User carries no tenant), and the organisation of a row is handed out beside
#   it.
# * The unread count is the person's own inbox row about the conversation
#   (Notification.inbox_unread), as in the list of one organisation.
# * A token client reads the same list (Api::V1::ConversationsController) with the reach
#   of its token (reach:): only the organisations the token reaches with every project
#   are found (Conversations.organisations_for, reach:), so no other one is loaded,
#   counted, named or accepted as `org`. Without a reach (the page) nothing is narrowed.
module Conversations
  class AcrossOrganisations
    # `org` names no organisation the list can show: a malformed id, a missing or foreign
    # organisation, a deactivated membership, an organisation in which conversations are
    # off. One answer for all of them.
    class UnknownOrganisation < StandardError; end

    # rows: the rows of the page shown. organisations: [{ id:, name: }], the organisations
    # that contribute (also with `org` set), by name. page: the Pagination::Page of the
    # list (a page behind the end is the last one).
    Result = Data.define(:rows, :organisations, :page)

    # One conversation as a list names it. people: everybody with a participant row, as
    # accounts, in the order they came (Conversation#people). organisation: the one it is
    # in. unread: the messages the person has not been shown. last_message: a
    # Conversations::LastMessages::Line, nil without a message. It answers what the row of
    # the list asks of a conversation (id, title, last_post_at, people, to_param), so the
    # list of one organisation and the list above them draw the same row.
    Row = Data.define(:id, :title, :last_post_at, :people, :organisation, :unread, :last_message) do
      def to_param = id
    end

    # One conversation while the page is cut: never handed out.
    Key = Struct.new(:organisation, :id, :at)
    private_constant :Key

    def self.call(user:, per_page:, org: nil, page: nil, reach: nil, archived: nil)
      new(user: user, per_page: per_page, org: org, page: page, reach: reach, archived: archived).call
    end

    # reach: a PersonalAccessToken::Reach that narrows the organisations (nil: none).
    # archived: true lists only what the person archived, false leaves it out (the
    # two views of the page); nil lists both (the token door, unchanged).
    def initialize(user:, per_page:, org: nil, page: nil, reach: nil, archived: nil)
      @user = user
      @per_page = per_page
      @org = org
      @page = page
      @reach = reach
      @archived = archived
    end

    def call
      on = Conversations.organisations_for(@user, reach: @reach).to_a
      chosen = narrowed(on)
      counts = chosen.index_with { |organisation| in_listed_organisation(organisation) { readable.count } }
      page = Pagination::Page.new(count: counts.values.sum, page: @page, limit: @per_page, past_end: :last)

      Result.new(rows: rows_of(keys_of_page(counts, page)), page: page,
                 organisations: on.map { |organisation| { id: organisation.id, name: organisation.name } })
    end

    private

    # THE read rule, under the tenant of the caller, narrowed to the person's
    # archive or to everything else when asked.
    def readable
      read = Conversation.visible_to(@user)
      case @archived
      when true then read.archived_by(@user)
      when false then read.not_archived_by(@user)
      else read
      end
    end

    # All of them, or the one `org` names among them. An empty `org` is no filter (the
    # select's "all").
    def narrowed(on)
      return on if @org.nil? || @org == ''

      id = Lalabase::Uuid.dashed(@org) if @org.is_a?(String)
      chosen = on.select { |organisation| organisation.id == id }
      raise UnknownOrganisation if id.nil? || chosen.empty?

      chosen
    end

    # The keys of the page: of every organisation that has a conversation its newest up to
    # the end of the page, merged, newest first, and cut.
    def keys_of_page(counts, page)
      depth = page.offset + page.limit
      keys = counts.flat_map do |organisation, count|
        next [] if count.zero?

        in_listed_organisation(organisation) do
          readable.order(last_post_at: :desc, id: :desc).limit(depth).pluck(:id, :last_post_at)
                  .map { |id, at| Key.new(organisation, id, at) }
        end
      end
      keys.sort { |one, other| [other.at, other.id] <=> [one.at, one.id] }.slice(page.offset, page.limit) || []
    end

    # The rows of the keys, in their order. A conversation that left the person's reach
    # between the two passes is no row.
    def rows_of(keys)
      rows = keys.group_by(&:organisation).each_with_object({}) do |(organisation, list), found|
        in_listed_organisation(organisation) { found.merge!(rows_in(organisation, list.map(&:id))) }
      end
      keys.filter_map { |key| rows[key.id] }
    end

    # Under the tenant of the organisation: { conversation id => Row }.
    def rows_in(organisation, ids)
      unread = Notification.inbox_unread(@user, organisation)
                           .where(notifiable_type: Notification::CONVERSATION_TYPE, notifiable_id: ids)
                           .pluck(:notifiable_id, :group_count).to_h
      last_messages = Conversations::LastMessages.call(user: @user, conversation_ids: ids)
      readable.with_people.where(id: ids).to_h do |conversation|
        [conversation.id, Row.new(id: conversation.id, title: conversation.title, last_post_at: conversation.last_post_at,
                                  people: conversation.people.freeze, organisation: organisation,
                                  unread: unread.fetch(conversation.id, 0), last_message: last_messages[conversation.id])]
      end
    end

    # Named so the loop per organisation has its own frame in the Prosopite stack
    # (spec/support/prosopite.rb): bounded by the person's organisations.
    def in_listed_organisation(organisation, &)
      ActsAsTenant.with_tenant(organisation, &)
    end
  end
end
