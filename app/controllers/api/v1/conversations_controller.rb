# frozen_string_literal: true

module Api
  module V1
    # The conversations of the token's owner (API 1.18): the list above the
    # organisations, one conversation, and the read of what a client showed;
    # since API 1.20 also a new conversation in one organisation (create).
    # The posts of a conversation are Api::V1::ConversationPostsController,
    # the people to write to Api::V1::ConversationRecipientsController.
    #
    # Who is answered is the rule of the data and three doors in front of it,
    # the same for every action of both controllers (Door below):
    # * the read rule, Conversation.visible_to, as policy_scope(Conversation)
    #   under the tenant of the conversation's organisation: a participant row,
    #   an active membership, an account. No project and no admin role.
    # * the switch of the conversations, asked of the organisation that is
    #   opened (Conversations.organisations_for, Conversations.enabled_in?).
    # * the reach of the token: an organisation it reaches with every project.
    #   A conversation belongs to no project, so a token limited to some
    #   projects reads none (the rule of Notification.readable for the rows
    #   about a conversation, and of the people directory). The reach is handed
    #   to whatever finds the organisations (reach:), where it is a condition of
    #   the statement (Organisation.reached_with_every_project): an organisation
    #   outside it is neither loaded nor searched, here or in a reader.
    #
    # A conversation that fails any of them answers like one that does not
    # exist: 404, one body. Neither controller ever answers 403 `forbidden`;
    # the only 403 is `read_only`, which BaseController answers a read-only
    # token on a write before anything is looked up, whatever the id names.
    #
    # Reads go through the readers of the web (Conversations::AcrossOrganisations,
    # Conversations::LastMessages, Conversations::Timeline), writes through its
    # actors (Actors::MarkConversationRead, Actors::PostToConversation,
    # Actors::StartConversation). Nothing here asks a table of the conversations
    # itself.
    class ConversationsController < BaseController
      # The doors of one conversation and of the organisations a token reads
      # conversations in. Shared with Api::V1::ConversationPostsController, so
      # both controllers open a conversation by the same lines.
      module Door
        extend ActiveSupport::Concern

        included do
          # The policy said no after the lookup said yes (the access went in
          # between): the conversation does not exist for this reader. Declared
          # here so it wins over BaseController's 403.
          rescue_from Pundit::NotAuthorizedError, with: :not_found
        end

        private

        # The organisations whose conversations this token reads, by name: the
        # owner's active organisations in which conversations are on, reached
        # by the token with every project. One statement finds them; no other
        # organisation of the owner is loaded.
        def conversation_organisations
          @conversation_organisations ||= Conversations.organisations_for(current_user, reach: current_token.reach).to_a
        end

        # Yields the conversation `id` names and its organisation, under the
        # tenant of that organisation. Raises RecordNotFound (the 404 of every
        # refusal) for an id that is no id, a conversation the owner does not
        # read, an organisation the token does not reach with every project
        # (the lookup does not go there), and an organisation in which
        # conversations are off.
        def with_conversation(id)
          organisation = Conversations::Locate.call(user: current_user, id: id, reach: current_token.reach)
          raise ActiveRecord::RecordNotFound if organisation.nil?
          raise ActiveRecord::RecordNotFound unless Conversations.enabled_in?(organisation)

          ActsAsTenant.with_tenant(organisation) do
            yield policy_scope(Conversation).with_people.find(Lalabase::Uuid.dashed(id)), organisation
          end
        end

        # Yields the organisation the path names (organisation_id) under its
        # tenant, for the doors that start something in it (API 1.20: whom to
        # write to, a new conversation). It is one of conversation_organisations
        # (the token reaches it with every project, the owner is an active
        # member, conversations are on there), and the owner may start a
        # conversation in it (ConversationPolicy#create?). A malformed or unknown
        # id and every refusal raise RecordNotFound or Pundit::NotAuthorizedError:
        # the one 404, never a 403.
        def with_conversation_organisation(id)
          wanted = Lalabase::Uuid.dashed(id.to_s)
          organisation = conversation_organisations.find { |candidate| candidate.id == wanted }
          raise ActiveRecord::RecordNotFound if organisation.nil?

          ActsAsTenant.with_tenant(organisation) do
            authorize Conversation, :create?
            yield organisation
          end
        end

        # What an actor of the conversations refused. `forbidden` is the access
        # that went between the lookup and the lock: the same 404. An unexpected
        # failure answers without the exception's text.
        def render_conversation_refusal(result)
          return not_found if result.code == :forbidden
          return render_error(error: 'internal_error', status: :internal_server_error) if result.code == :internal_error

          render_error(error: result.code, errors: result.errors, status: :unprocessable_content)
        end

        # How many conversations of each of these organisations hold something
        # the owner has not read: their unread inbox rows about a conversation,
        # one row per conversation (Notification.messages_unread, the inbox rule).
        def unread_conversations_in(organisations)
          organisations.to_h do |organisation|
            [organisation.id, in_listed_organisation(organisation) { Notification.messages_unread(current_user, organisation).count }]
          end
        end

        # A parameter that is no text is no value: no post named, no body.
        def text_parameter(name)
          value = params[name]
          value.is_a?(String) ? value : nil
        end

        # One read per organisation of the owner, each under its own tenant.
        # Named like the loop of Conversations::AcrossOrganisations, which it
        # continues: spec/support/prosopite.rb knows the frame by this name,
        # bounded by the owner's organisations.
        def in_listed_organisation(organisation, &)
          ActsAsTenant.with_tenant(organisation, &)
        end
      end

      include Door

      DEFAULT_PER_PAGE = 25
      MAX_PER_PAGE = 100
      # Distinct organisations a list may name (the bound of notifications.list).
      MAX_CHOICES = 100

      # A parameter of the list the endpoint cannot take.
      class InvalidParameter < StandardError; end

      # What the list shows: its rows, the page it answered and the total.
      Listing = Data.define(:rows, :page, :total)

      idempotent :read
      # Declared before `idempotent :create`, so it wraps the lookup of the key,
      # the write and the storing of its answer.
      around_action :one_start_per_key, only: :create
      idempotent :create

      rescue_from InvalidParameter, with: :bad_request
      # An organisation the request named that left the list between the choice
      # and the read (a request that named none chooses again, #choice_and_listing).
      rescue_from Conversations::AcrossOrganisations::UnknownOrganisation, with: :not_found

      # GET /api/v1/conversations?organisation_ids[]=<uuid>&page=&per_page=
      #
      # Every conversation the owner reads in the organisations of the token in
      # which conversations are on, the newest post first (last_post_at, then
      # id). organisation_ids[] narrows; one that is not among them is a 404,
      # as notifications.list answers an organisation out of reach. Every
      # number of `meta` counts the same narrowed selection. A page past the
      # end is the last page, and meta.page says which page was answered.
      def index
        # The rows come through Conversation.visible_to inside
        # Conversations::AcrossOrganisations; a policy_scope here would be a
        # second copy nothing reads.
        skip_policy_scope
        page = whole_number(:page, default: 1, max: ListPaging::MAX_PAGE)
        per_page = whole_number(:per_page, default: DEFAULT_PER_PAGE, max: MAX_PER_PAGE)
        chosen, listing = choice_and_listing(page: page, per_page: per_page)
        unread = unread_conversations_in(chosen)
        person_ref.preload(listing.rows.flat_map { |row| [*row.people, row.last_message&.author] })

        render json: {
          data: listing.rows.map { |row| ConversationsSerializer.row(row, person_ref: person_ref) },
          meta: { page: listing.page, per_page: per_page, total: listing.total, unread_conversations: unread.values.sum,
                  by_organisation: chosen.map { |org| { id: org.id, name: org.name, unread_conversations: unread.fetch(org.id) } } }
        }
      end

      # GET /api/v1/conversations/:id
      def show
        with_conversation(params[:id]) do |conversation, organisation|
          authorize conversation, :show?

          render json: { data: head_of(conversation, organisation) }
        end
      end

      # POST /api/v1/conversations/:id/read with up_to, the id of the newest
      # post the client showed. The mark moves forward to that post and never
      # back (Actors::MarkConversationRead); the answer names the mark and both
      # counts as they stand after the write, so a client computes neither.
      # With an Idempotency-Key a repeated request gets the stored answer, so
      # its counts are those of the first answer; the mark itself is safe to
      # send again without a key, and then the counts are of that moment.
      def read
        with_conversation(params[:id]) do |conversation, organisation|
          authorize conversation, :read?
          result = Actors::MarkConversationRead.call(conversation: conversation, current_user: current_user,
                                                     up_to: text_parameter(:up_to))
          next render_conversation_refusal(result) unless result.success?

          render json: { data: { id: conversation.id, read_position: conversation.read_position_of(current_user),
                                 unread: unread_messages_of(conversation, organisation),
                                 unread_conversations: unread_conversations_in(conversation_organisations).values.sum } }
        end
      end

      # POST /api/v1/organisations/:organisation_id/conversations with
      # recipient_ids[] (ids of conversations.recipients), body (plain text) and,
      # optionally, title and project_id (API 1.20). Starts the conversation
      # through the writer of the web, Actors::StartConversation, with origin
      # `token`: it looks every recipient up among the people the owner may
      # write to and the project among the projects the owner sees there, and the
      # recipients get their inbox rows, open pages their live signal. Answers
      # the head of the new conversation as conversations.show does, 201.
      def create
        with_conversation_organisation(params[:organisation_id]) do |organisation|
          result = Actors::StartConversation.call(organisation: organisation, params: start_params,
                                                  current_user: current_user, origin: 'token')
          next render_conversation_refusal(result) unless result.success?

          conversation = policy_scope(Conversation).with_people.find(result.resource.id)
          render json: { data: head_of(conversation, organisation) }, status: :created
        end
      end

      private

      # What the writer of the web takes, read as conversations.post reads its
      # body: a value that is no text is no value. recipient_ids is a list; a
      # single value is a list of one, and an entry that is no id refuses the
      # conversation (invalid_recipient).
      def start_params
        { recipient_ids: Array.wrap(params[:recipient_ids]), body: text_parameter(:body),
          title: text_parameter(:title), project_id: text_parameter(:project_id) }
      end

      # Requests of one token with one Idempotency-Key run one after the other,
      # and the conversation commits together with its remembered answer: the
      # rule of a reply (ConversationPostsController#one_request_per_key), for
      # the same reasons. Two requests that arrive together would both find no
      # stored answer and both start a conversation; a process that ends between
      # the write and the remembering would leave a conversation the retry starts
      # again. The lock is the transaction's; an answer that is no success rolls
      # back. Without a key nothing is locked and nothing is wrapped.
      def one_start_per_key
        key = Mcp::IdempotencyStore.client_key(request.headers[Api::V1::Idempotent::HEADER])
        return yield unless key && Mcp::IdempotencyStore.storable_key?(key)

        lock = Digest::SHA256.hexdigest("conversation-start:#{current_token.id}:#{key}")[0, 15].to_i(16)
        ApplicationRecord.transaction do
          ApplicationRecord.connection.select_value(
            ApplicationRecord.sanitize_sql_array(['SELECT 1 FROM pg_advisory_xact_lock(?)', lock])
          )
          yield
          raise ActiveRecord::Rollback unless response.successful?
        end
      end

      def head_of(conversation, organisation)
        last_message = Conversations::LastMessages.call(user: current_user, conversation_ids: [conversation.id])[conversation.id]
        person_ref.preload([*conversation.people, last_message&.author])
        ConversationsSerializer.head(
          conversation: conversation, organisation: organisation, project: label_project(conversation),
          last_message: last_message,
          unread: unread_messages_of(conversation, organisation),
          read_position: conversation.read_position_of(current_user), state: state_of(conversation),
          person_ref: person_ref
        )
      end

      # The project a conversation is labelled with, only for a reader who may
      # see that project: the label is its creator's and gives no right.
      def label_project(conversation)
        return nil unless conversation.project_id

        policy_scope(Project).find_by(id: conversation.project_id)
      end

      # Whether a message can be written now: Conversation#state_for, the one
      # owner of the state, which asks the two refusals of
      # Actors::PostToConversation in its order (`alone` counts an invitation
      # into the conversation that can still be accepted). A hint for a client:
      # the actor decides again under the lock.
      def state_of(conversation)
        conversation.state_for(current_user)
      end

      # The owner's unread messages in one conversation: the count of their own
      # unread inbox row about it, 0 without one.
      def unread_messages_of(conversation, organisation)
        Notification.inbox_unread(current_user, organisation)
                    .where(notifiable_type: Notification::CONVERSATION_TYPE, notifiable_id: conversation.id)
                    .pick(:group_count).to_i
      end

      # All organisations the token reads conversations in, or the ones the
      # request names among them, by name.
      def chosen_organisations
        ids = organisation_ids
        return conversation_organisations if ids.nil?

        chosen = conversation_organisations.select { |organisation| ids.include?(organisation.id) }
        raise ActiveRecord::RecordNotFound unless chosen.size == ids.size

        chosen
      end

      # The organisations of the list and its page. An organisation can leave
      # between the two (its switch, the membership), and the reader then knows
      # it no longer. A request that named it gets the 404. A request that
      # named none never does: it chooses again, once and past the query cache,
      # and lists what is there now.
      def choice_and_listing(page:, per_page:)
        chosen = chosen_organisations
        [chosen, listing_of(chosen, page: page, per_page: per_page)]
      rescue Conversations::AcrossOrganisations::UnknownOrganisation
        raise if organisation_ids

        @conversation_organisations = nil
        ApplicationRecord.uncached do
          chosen = chosen_organisations
          [chosen, listing_of(chosen, page: page, per_page: per_page)]
        end
      end

      # The list read by Conversations::AcrossOrganisations within the reach of
      # the token: the one organisation that is chosen, or all the organisations
      # the token reads conversations in (no `org`) when the choice is all of
      # them. It takes one organisation or all, so a choice of several among
      # them is read once per organisation and merged in its order.
      #
      # Without `org` the reader finds the organisations by itself, a moment
      # after the choice here. Its page is the answer only when it read the
      # chosen ones and no other: an organisation that joined in between (its
      # switch) waits for the next request. One the token does not reach is
      # never among them, whenever it is switched on.
      def listing_of(chosen, page:, per_page:)
        return merged_listing(chosen, page: page, per_page: per_page) unless chosen.one? || chosen.size == conversation_organisations.size

        read = Conversations::AcrossOrganisations.call(user: current_user, reach: current_token.reach, page: page,
                                                       per_page: per_page, org: (chosen.first.id if chosen.one?))
        return merged_listing(chosen, page: page, per_page: per_page) unless chosen.one? || read_exactly?(read, chosen)

        Listing.new(rows: read.rows, page: read.page.page, total: read.page.count)
      end

      def read_exactly?(read, chosen)
        read.organisations.pluck(:id).sort == chosen.map(&:id).sort
      end

      # The rows of several organisations as one page: of each its newest rows
      # up to the end of the page asked for, merged newest first (last_post_at,
      # then id) and cut. The page is the list's (Pagination::Page, a page past
      # the end is the last one), as Conversations::AcrossOrganisations cuts its own.
      def merged_listing(chosen, page:, per_page:)
        reads = chosen.map do |organisation|
          Conversations::AcrossOrganisations.call(user: current_user, reach: current_token.reach, org: organisation.id,
                                                  page: 1, per_page: page * per_page)
        end
        shown = Pagination::Page.new(count: reads.sum { |read| read.page.count }, page: page, limit: per_page, past_end: :last)
        rows = reads.flat_map(&:rows).sort { |one, other| [other.last_post_at, other.id] <=> [one.last_post_at, one.id] }
        Listing.new(rows: rows.slice(shown.offset, shown.limit) || [], page: shown.page, total: shown.count)
      end

      # organisation_ids[] as notifications.list reads it: nil for none, the
      # canonical ids otherwise. Anything that is no list of UUIDs is refused.
      def organisation_ids
        value = params[:organisation_ids]
        return nil if value.nil? || (value.is_a?(String) && value.strip.empty?)
        raise InvalidParameter, refusal(:not_a_list, name: 'organisation_ids') unless value.is_a?(Array)

        ids = value.filter_map { |entry| organisation_id(entry) }.uniq
        raise InvalidParameter, refusal(:too_many, name: 'organisation_ids', max: MAX_CHOICES) if ids.size > MAX_CHOICES

        ids.presence
      end

      def organisation_id(entry)
        raise InvalidParameter, refusal(:entry_not_text, name: 'organisation_ids') unless entry.is_a?(String)

        text = entry.strip
        return nil if text.empty?

        Lalabase::Uuid.dashed(text) || raise(InvalidParameter, refusal(:organisation_entry, shown: text.inspect))
      end

      # The wordings of notifications.list for the same refusals, in the token
      # owner's language (built inside the action).
      def refusal(key, **values)
        I18n.t("services.notifications.inbox_query.#{key}", **values)
      end

      # A whole number from 1 to max, absent or blank the default, read the
      # strict way (ListPaging.strict_number): a value outside is refused, not cut.
      def whole_number(name, default:, max:)
        ListPaging.strict_number(params[name], name: name, default: default, max: max)
      end
    end
  end
end
