# frozen_string_literal: true

# The single actions of the token inbox on ONE row (POST
# /api/v1/notifications/:id/{mark_as_read,archive,mark_as_unread}): the one
# place where they write, so they cannot overtake each other on the same row.
#
# Lock the row through InboxQuery in the same transaction as the write. A ticket
# move updates the notification's project_id. PostgreSQL rechecks the inbox
# predicate if the locking SELECT waits for that move, so a row that has left
# the token's reach raises RecordNotFound.
#
#   read     Notification#mark_as_read!   (nothing on a read or archived row)
#   archive  Notification#archive!
#   unread   Notification#mark_as_unread! only on a read row: an unread row
#            stays as it is (no write, nothing for the live signals), and an
#            archived row stays archived (the web's way back from the archive
#            is "unarchive", Actors::ChangeNotificationState)
#
# Without the lock an unread request that loaded the row as read wrote "queued"
# over an archive that committed meanwhile, and two copies of one request both
# wrote. Guard: spec/services/notifications/row_state_concurrency_spec.rb.
#
# One row and no bundle: the token inbox lists rows, and a client acts on the
# row it shows (the web's row menu takes the other rows about the same subject
# along, Notifications::SubjectBundle). Runs under the row's organisation as
# tenant, as the web's actor does.
#
# Entry point: change
module Notifications
  class RowState
    CHANGES = %i[read unread archive].freeze

    # @return [Notification] the row as it is after the change
    def self.change(id:, user:, reach:, to:)
      raise ArgumentError, "unknown change #{to.inspect}" unless CHANGES.include?(to)

      ActsAsTenant.without_tenant do
        Notification.transaction do
          visible = InboxQuery.relation(user: user, reach: reach, status: 'all', include_archived: true)
          notification = visible.lock.find(id)
          ActsAsTenant.with_tenant(notification.organisation) { apply(notification, to) }
          notification
        end
      end
    end

    def self.apply(notification, change)
      case change
      when :read then notification.mark_as_read!
      when :archive then notification.archive!
      when :unread then notification.mark_as_unread! if notification.state_read?
      end
    end
    private_class_method :apply
  end
end
