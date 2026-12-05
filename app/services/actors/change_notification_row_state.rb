# frozen_string_literal: true

# app/services/actors/change_notification_row_state.rb
#
# One action of the token inbox on ONE row: the write behind POST
# /api/v1/notifications/:id/{mark_as_read,archive,mark_as_unread} and behind the
# MCP tool mark_notification_read, so that none of them can undo another one on
# the same row.
#
# The row is locked through InboxQuery in the same transaction as the write, and
# the change is decided on the row as it is under the lock. A ticket move updates
# the notification's project_id. PostgreSQL rechecks the inbox predicate if the
# locking SELECT waits for that move, so a row that has left the token's reach
# is not found (failure code :not_found), like a missing one.
#
#   read     Notification#mark_as_read!   nothing on a read or archived row
#   archive  Notification#archive!        nothing on an archived row: its
#                                         archived_at stays, no signal fires
#   unread   Notification#mark_as_unread! only on a read row: an unread row
#            stays as it is (no write, nothing for the live signals), and an
#            archived row stays archived
#
# "unread" differs from the web on purpose. The web's row menu brings an
# archived row back as unread (Actors::ChangeNotificationState#perform_unread),
# because its archive view offers that way out. The token inbox lists no
# archive, so a client asks for "unread" on a row it shows as read, and an
# unread request that raced an archive must not undo it.
#
# Without the lock an unread request that loaded the row as read wrote "queued"
# over an archive that committed meanwhile, and two copies of one request both
# wrote. Guard: spec/services/actors/change_notification_row_state_concurrency_spec.rb.
#
# One row and no bundle: the token inbox lists rows, and a client acts on the
# row it shows (the web's row menu takes the other rows about the same subject
# along, Notifications::SubjectBundle). The write runs under the row's
# organisation as tenant, as the web's actor does.
module Actors
  class ChangeNotificationRowState < BaseActor
    CHANGES = %i[read unread archive].freeze

    # @param id [String] the notification, as the client names it
    # @param reach [PersonalAccessToken::Reach] what the token reaches
    # @param change [Symbol] one of CHANGES
    def initialize(id:, reach:, change:, current_user:)
      super()
      @id = id
      @reach = reach
      @change = change
      @current_user = current_user
    end

    def record
      @notification
    end

    def perform
      raise ActorError.new("unknown change #{@change.inspect}", code: :invalid_input) unless CHANGES.include?(@change)

      ActsAsTenant.without_tenant do
        visible = Notifications::InboxQuery.relation(user: current_user, reach: @reach, status: 'all',
                                                     include_archived: true)
        @notification = visible.lock.find_by(id: @id)
        raise ActorError.new('notification not found', code: :not_found) unless @notification

        ActsAsTenant.with_tenant(@notification.organisation) { apply }
      end
    end

    private

    def apply
      case @change
      when :read then @notification.mark_as_read!
      when :archive then @notification.archive! unless @notification.state_archived?
      when :unread then @notification.mark_as_unread! if @notification.state_read?
      end
    end
  end
end
