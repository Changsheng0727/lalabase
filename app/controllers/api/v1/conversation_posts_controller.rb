# frozen_string_literal: true

module Api
  module V1
    # The posts of one conversation (API 1.18): a page of them, and a new
    # message. The conversation is opened by the doors of
    # Api::V1::ConversationsController (Door): the read rule, the switch of its
    # organisation and the reach of the token, one 404 for every refusal.
    #
    # The page is Conversations::Timeline, the reader of the web: cut by the
    # position of a post, never by a page number or a time. The write is
    # Actors::PostToConversation with origin `token`, the writer of the web: the
    # others get their inbox row, open pages their live signal, and the author
    # has read up to `seen_up_to` and no further.
    class ConversationPostsController < BaseController
      include ConversationsController::Door

      # Declared before `idempotent`, so it wraps the lookup of the key, the
      # write and the storing of its answer.
      around_action :one_request_per_key, only: :create
      idempotent :create

      # A cursor that is no position, or both cursors at once.
      rescue_from Conversations::Timeline::InvalidCursor, with: :bad_request

      # GET /api/v1/conversations/:conversation_id/posts?before=<position>&after=<position>&per_page=
      #
      # Without a cursor the newest posts, with `before` the posts just before
      # that position, with `after` the posts just behind it; oldest first.
      # `meta.older` and `meta.newer` say whether posts stand beyond the page
      # (an `after` page does not ask what lies before it: null).
      def index
        with_conversation(params[:conversation_id]) do |conversation, _organisation|
          authorize conversation, :show?
          limit = ListPaging.strict_number(params[:per_page], name: :per_page, default: Conversations::Timeline::DEFAULT_LIMIT,
                                                              max: Conversations::Timeline::MAX_LIMIT)
          page = Conversations::Timeline.call(conversation: conversation, user: current_user,
                                              before: params[:before], after: params[:after], limit: limit)

          render json: { data: page.items.map { |post| ConversationsSerializer.post(post) },
                         meta: { older: page.older, newer: page.newer } }
        end
      end

      # POST /api/v1/conversations/:conversation_id/posts with body (plain
      # text) and, optionally, seen_up_to (the id of the newest post the client
      # showed). Answers the post, 201.
      def create
        with_conversation(params[:conversation_id]) do |conversation, _organisation|
          authorize conversation, :create_post?
          result = Actors::PostToConversation.call(
            conversation: conversation, params: { body: text_parameter(:body) }, current_user: current_user,
            origin: 'token', seen_up_to: text_parameter(:seen_up_to).presence
          )
          next render_conversation_refusal(result) unless result.success?

          render json: { data: ConversationsSerializer.post(result.resource) }, status: :created
        end
      end

      private

      # Requests of one token with one Idempotency-Key run one after the other,
      # and the message commits together with its remembered answer.
      #
      # The store of the keys writes first and remembers then
      # (Mcp::IdempotencyStore). Two requests that arrive together, a retry
      # after a timeout while the first one still runs, would both find no
      # answer and both write: so the second waits for the first, finds its
      # answer and replays it. And a process that ends between the write and
      # the remembering would leave a message without its key, which the retry
      # writes again: so one transaction holds both. A message twice in a
      # conversation cannot be taken back.
      #
      # A session lock, because it has to outlast the commit; taken and
      # released on one connection. An answer that is no success rolls back:
      # inside this transaction the actor's own is a part of it and no longer
      # undoes a refused write by itself. Without a key nothing is locked and
      # nothing is wrapped.
      def one_request_per_key
        key = Mcp::IdempotencyStore.client_key(request.headers[Api::V1::Idempotent::HEADER])
        return yield unless key && Mcp::IdempotencyStore.storable_key?(key)

        lock = Digest::SHA256.hexdigest("conversation-post:#{current_token.id}:#{key}")[0, 15].to_i(16)
        ApplicationRecord.connection_pool.with_connection do |connection|
          connection.select_value(ApplicationRecord.sanitize_sql_array(['SELECT pg_advisory_lock(?)', lock]))
          begin
            ApplicationRecord.transaction do
              yield
              raise ActiveRecord::Rollback unless response.successful?
            end
          ensure
            connection.select_value(ApplicationRecord.sanitize_sql_array(['SELECT pg_advisory_unlock(?)', lock]))
          end
        end
      end
    end
  end
end
