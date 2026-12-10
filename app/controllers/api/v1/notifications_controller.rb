# frozen_string_literal: true

module Api
  module V1
    # Returns notifications of the authenticated user, as far as the token reaches
    # (the organisations in scope and, within them, the linked projects). Rows and
    # their JSON come from Notifications::InboxQuery + Serializer, the same objects
    # the MCP tool list_notifications answers with (D4).
    class NotificationsController < BaseController
      # Deliberate opt-out from the Pundit tripwire: authorization here is the
      # token reach (PersonalAccessToken#reach) + ownership (recipient = current
      # user), both applied inside InboxQuery on every query; a Pundit layer would
      # sit on top without additional guarantee. New actions in this controller
      # MUST read through InboxQuery (.call, .relation, or Actors::ChangeNotificationRowState).
      skip_after_action :verify_authorized
      skip_after_action :verify_policy_scoped

      idempotent :mark_as_read, :archive, :mark_all_as_read, :mark_as_unread

      rescue_from Notifications::InboxQuery::InvalidArgument, with: :bad_request
      # Declared after InvalidArgument (its parent) so it wins: a project or an
      # organisation outside the reach is a 404 here, like every other out-of-scope project.
      rescue_from Notifications::InboxQuery::NotReachable, with: :not_found

      # GET /api/v1/notifications?status=unread|read|all&since=<ISO 8601, activity after>
      #   &arrived_since=<ISO 8601, arrived after>&organisation_id=<uuid>&project_id=<uuid>&page=&per_page=
      # `since` keeps the rows whose latest event happened after it (last_event_at),
      # newest event first, as before API 1.16. A row the fanout wrote late keeps
      # the old time of its event, so a client that polls asks with `arrived_since`
      # (1.16): the rows whose latest event reached the inbox after it (arrived_at),
      # newest arrival first, from a little before the newest arrived_at it saw,
      # replacing the rows it holds by id (InboxQuery#relation says why).
      # In the query string a `+` in the offset of a time must be sent as %2B
      # (an unencoded + arrives as a space and is refused); `Z` needs no encoding.
      # API 1.17 (notifications.filters): organisation_ids[]=<uuid>&kinds[]=<kind>&q=<text>
      # narrow the rows and every counter after the rights; InboxQuery owns their rules.
      # API 1.18 (notifications.listed_elsewhere): listed_elsewhere=exclude leaves out
      # the rows about a conversation where conversations are on (Inbox::ListedElsewhere),
      # in the rows and in every counter, for a client that lists conversations in a
      # place of their own; `include` and no parameter answer as before.
      # API 1.22 (notifications.bundles): bundle=subject answers one row per subject
      # (ticket, project, conversation), the list the web inbox shows, by the rule
      # of Notifications::SubjectBundle: the row is the subject's newest event and
      # carries `bundle` (total, unread, arrived_at), bundles come by their newest
      # arrival, and meta.total counts bundles. A bundle is made of the rows the
      # other parameters let through. Refused together with since or arrived_since;
      # `none` and no parameter answer as before.
      def index
        page = Notifications::InboxQuery.call(
          user: current_user, reach: current_token.reach,
          status: params[:status], since: params[:since], arrived_since: params[:arrived_since],
          project_id: params[:project_id], organisation_id: params[:organisation_id],
          organisation_ids: params[:organisation_ids], kinds: params[:kinds], search: params[:q],
          listed_elsewhere: params[:listed_elsewhere], bundle: params[:bundle],
          page: params[:page], per_page: params[:per_page]
        )

        render json: {
          data: Notifications::Serializer.rows(page.rows, viewer: current_user, bundles: page.bundles,
                                                          person_ref: person_ref),
          meta: { page: page.page, per_page: page.per_page, total: page.total, unread_total: page.unread_total,
                  since: page.since&.iso8601, arrived_since: page.arrived_since&.iso8601,
                  by_organisation: page.by_organisation }
        }
      end

      # The three single actions write through Actors::ChangeNotificationRowState,
      # which locks the row and decides on it as it is then: none of them can undo
      # another one that landed after the lookup (an archived row stays archived).
      #
      # API 1.22 (notifications.bundles): with bundle=subject the row stands for its
      # subject, as a row of a list of bundles does. mark_as_read and archive then
      # take every notification of the owner about the same subject along,
      # mark_as_unread flips only the named row back, and each answer adds `bundle`:
      # { total, unread, unread_before }, the notifications about the subject that
      # are in the inbox after the write, how many of them are unread, and how many
      # were unread before it. Any other value of bundle is a 400.

      # POST /api/v1/notifications/:id/mark_as_read
      def mark_as_read
        change_row(:read) { |row| { id: row.id, state: row.state, read_at: row.read_at&.iso8601 } }
      end

      # POST /api/v1/notifications/:id/archive: an archived row stays as it was archived.
      def archive
        change_row(:archive) { |row| { id: row.id, state: row.state } }
      end

      # POST /api/v1/notifications/:id/mark_as_unread (API 1.17): a read row becomes
      # unread; an unread row and an archived row stay as they are, the answer says which.
      # Unlike the web's row menu it never brings an archived row back: the token
      # inbox lists no archive (Actors::ChangeNotificationRowState says why).
      def mark_as_unread
        change_row(:unread) { |row| { id: row.id, state: row.state, read_at: row.read_at&.iso8601 } }
      end

      # POST /api/v1/notifications/mark_all_as_read
      def mark_all_as_read
        affected = ActsAsTenant.without_tenant do
          ids = Notifications::InboxQuery.relation(user: current_user, reach: current_token.reach, status: 'unread')
                                         .pluck(:id)
          # Bulk update via bulk_transition! (skips callbacks, refreshes the org switcher signal).
          # `.unread` keeps the state check INSIDE the UPDATE: a row archived (or
          # read) between the pluck and the write is left alone instead of being
          # flipped to read with its archived_at still set, which would put it
          # back into the inbox.
          Notification.where(id: ids).unread.bulk_transition!(state: :read, read_at: Time.current)
          ids
        end

        render json: { data: { marked_read_count: affected.size, marked_read_ids: affected } }
      end

      private

      # Renders the row the block describes, or the refusal: a row out of reach or
      # missing is a 404, as before the write.
      def change_row(change)
        result = Actors::ChangeNotificationRowState.call(
          id: params[:id], reach: current_token.reach, change: change, current_user: current_user,
          bundle: Notifications::InboxQuery.bundled?(params[:bundle])
        )
        if result.success?
          data = yield(result.resource)
          return render(json: { data: result.bundle ? data.merge(bundle: result.bundle) : data })
        end
        return not_found if result.code == :not_found
        return render_error(error: 'internal_error', status: :internal_server_error) if result.code == :internal_error

        render_error(error: result.code, errors: result.errors, status: :unprocessable_content)
      end
    end
  end
end
