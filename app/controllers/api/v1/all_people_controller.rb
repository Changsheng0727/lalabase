# frozen_string_literal: true

module Api
  module V1
    # The people above the organisations for a program that holds a token (API 1.19): the
    # list of the web page /people and the card of one person, over every organisation of
    # the token's owner. The token twin of AllPeopleController; it reads nothing itself.
    #
    # * One read: People::AcrossOrganisations builds the list, People::MergedCard the card,
    #   with the reader of the same request (across:). Who is one person (the account rule
    #   and the merges of the token's owner, a merge shown to its owner alone) and which
    #   fields a card has are decided there, not here.
    # * Who is answered: an organisation contributes when the token reaches it with every
    #   project (reach:, PersonalAccessToken::Reach#every_project?, the rule of the people
    #   door of one organisation), its owner is an active member there and holds the people
    #   right (PersonPolicy.view_allowed?, asked by the reader per organisation under its
    #   tenant). Any other organisation is left out of every row, source and number.
    # * Refusals: no 403. An organisation_id that names no contributing organisation and an
    #   id that names nobody the reader shows answer the same 404, whatever the reason.
    #   A parameter outside its form answers 400. A page beyond the end is no refusal: no
    #   rows, the number asked for and the total.
    # * Fields: Api::V1::AllPeopleSerializer names every key; a row has no contact details
    #   and no notes, and nothing of the web's actions (the merge, lanes, edits, takeover)
    #   leaves. The picture does since API 1.27.0, as `picture` of row and card
    #   (Api::V1::PersonRef): the one the web shows beside the name.
    # * Read only: the router has index and show, nothing that writes.
    class AllPeopleController < BaseController
      DEFAULT_PER_PAGE = People::AcrossOrganisations::PER_PAGE
      MAX_PER_PAGE = 100

      # A list parameter outside its form (q).
      class InvalidParameter < StandardError; end

      before_action :reject_unreadable_query, if: -> { @unreadable_query }

      rescue_from InvalidParameter, with: :bad_request
      rescue_from People::AcrossOrganisations::UnknownOrganisation, with: :not_found

      # GET /api/v1/people?q=&organisation_id=&page=&per_page=
      def index
        # The reader asks the people right per organisation, under its tenant, and reads
        # each directory through People::Lookup; a policy_scope here would be a second rule
        # nothing reads.
        skip_policy_scope
        page = whole_number(:page, default: 1, max: ListPaging::MAX_PAGE)
        per_page = whole_number(:per_page, default: DEFAULT_PER_PAGE, max: MAX_PER_PAGE)
        # A page beyond the end is empty, with its own number, as at the door of one
        # organisation; the web page holds it at the last page instead.
        result = reader(query: query, org: params[:organisation_id], page: page, per_page: per_page,
                        hold_last_page: false).call

        person_ref.preload(result.rows.map(&:avatar_user))
        render json: AllPeopleSerializer.list(result, person_ref: person_ref)
      end

      # GET /api/v1/people/:id, the id "<organisation id>:<entry address>" of any source.
      def show
        # The card is read through the reader of this request, which asks the people right
        # per organisation under its tenant; there is no record here to authorize.
        skip_authorization
        card = People::MergedCard.call(viewer: current_user, address: address, across: reader, include_actions: false)
        raise ActiveRecord::RecordNotFound unless card

        person_ref.preload([card.avatar_user])
        render json: AllPeopleSerializer.card(card, person_ref: person_ref)
      end

      private

      # Rails reads the query for its log payload before callbacks and rescue_from.
      # Successful parses are cached. Discard an unreadable query so instrumentation
      # can run, then report it after token authentication in the owner's language.
      def process_action(...)
        begin
          request.query_parameters
        rescue ActionController::BadRequest
          request.set_header('QUERY_STRING', '')
          @unreadable_query = true
        end
        super
      end

      def reject_unreadable_query
        render_error(error: 'bad_request', status: :bad_request, message: I18n.t('services.all_people_api.invalid_query'))
      end

      # A new reader per request, narrowed by the token's reach. The card gets this one
      # (across:): without it the card would build a reader without the reach.
      def reader(**options)
        People::AcrossOrganisations.new(viewer: current_user, reach: current_token.reach, **options)
      end

      # The address of the card in lower case: a client may write the ids of an address in
      # capitals. Here only, at the token door; the shared parser of an entry
      # (Meetings::ParticipantLinkChoice) keeps a capitalised id unknown, as the people page,
      # the door of one organisation and the assistant answer it.
      def address
        params[:id].to_s.downcase
      end

      def query
        value = params[:q]
        return nil if value.nil?
        raise InvalidParameter, I18n.t('services.all_people_api.search_not_text') unless value.is_a?(String)

        value
      end

      # A whole number from 1 to max, absent or blank the default, read the strict way
      # (ListPaging.strict_number): a value outside is refused, not cut.
      def whole_number(name, default:, max:)
        ListPaging.strict_number(params[name], name: name, default: default, max: max)
      end
    end
  end
end
