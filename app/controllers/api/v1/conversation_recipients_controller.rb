# frozen_string_literal: true

module Api
  module V1
    # Whom the token's owner may write to in a new conversation of one
    # organisation (API 1.20, conversations.recipients): the people of the web
    # form, Conversations::Recipients, and nobody else. An external member of one
    # project finds the people of that project and the account admins, never the
    # members of another project, neither as a row nor in the total.
    #
    # The organisation is opened by the door of the conversations
    # (ConversationsController::Door#with_conversation_organisation): the token
    # reaches it with every project, the owner is an active member, conversations
    # are on there, the owner may start one. Every refusal is the one 404. A
    # read-only token reads.
    #
    # q narrows by a part of the name in any case; blank is the first page by
    # name. Pages as people.list reads them (ListPaging.strict_number): 25 rows
    # by default, at most 100, a page past the end is empty. A value the list
    # cannot take is refused with 422 and the wording of people.list (page,
    # per_page) and of the notifications search (q), never cut.
    class ConversationRecipientsController < BaseController
      include ConversationsController::Door

      DEFAULT_PER_PAGE = 25
      MAX_PER_PAGE = 100
      # Characters of q after trimming, as the notifications search takes it.
      MAX_QUERY_LENGTH = Notifications::InboxQuery::MAX_QUERY_LENGTH

      # A parameter of the list the endpoint cannot take.
      class InvalidParameter < StandardError; end

      rescue_from InvalidParameter, ListPaging::InvalidArgument, with: :invalid_parameter

      # GET /api/v1/organisations/:organisation_id/conversation_recipients?q=&page=&per_page=
      def index
        with_conversation_organisation(params[:organisation_id]) do |organisation|
          # The people come through Conversations::Recipients, which asks
          # MembershipPolicy::Scope itself; a policy_scope here would be a second
          # copy nothing reads.
          skip_policy_scope
          page = ListPaging.strict_number(params[:page], name: :page, default: 1, max: ListPaging::MAX_PAGE)
          per_page = ListPaging.strict_number(params[:per_page], name: :per_page, default: DEFAULT_PER_PAGE,
                                                                 max: MAX_PER_PAGE)
          people = Conversations::Recipients.for(user: current_user, organisation: organisation, search: query)
          rows = people.order(:first_name, :last_name, :id).limit(per_page).offset((page - 1) * per_page)
                       .includes(PersonRef::PICTURE)

          render json: { data: rows.map { |user| person_ref.call(user) },
                         meta: { page: page, per_page: per_page, total: people.count } }
        end
      end

      private

      # The search text: trimmed, blank is no search. The checks and their
      # wordings of the notifications search (Notifications::InboxQuery#parse_search):
      # a list or a hash, a text that is no UTF-8, a NUL (PostgreSQL cannot hold
      # one in a text) and a text above MAX_QUERY_LENGTH characters are refused.
      def query
        value = params[:q]
        return nil if value.nil?
        raise InvalidParameter, refusal(:search_not_text) unless value.is_a?(String)
        raise InvalidParameter, refusal(:search_not_utf8) unless value.valid_encoding?
        raise InvalidParameter, refusal(:search_nul) if value.include?("\x00")

        text = value.strip
        return nil if text.empty?
        raise InvalidParameter, refusal(:search_too_long, max: MAX_QUERY_LENGTH) if text.length > MAX_QUERY_LENGTH

        text
      end

      # In the token owner's language (built inside the action).
      def refusal(key, **values)
        I18n.t("services.notifications.inbox_query.#{key}", **values)
      end

      # 422, as the plan of conversations.recipients names it, in the form of the
      # other 422 invalid_input of the API (tickets.show's paging).
      def invalid_parameter(exception)
        render_error(error: 'invalid_input', code: 'invalid_input', message: exception.message,
                     status: :unprocessable_content)
      end
    end
  end
end
