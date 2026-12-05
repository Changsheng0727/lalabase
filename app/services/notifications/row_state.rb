# frozen_string_literal: true

# The single actions of the token inbox on ONE row (POST
# /api/v1/notifications/:id/{mark_as_read,archive,mark_as_unread}): the one
# place where they write, so they cannot overtake each other on the same row.
#
# The caller found the row through its own gate (InboxQuery, recipient and
# reach) and holds a copy loaded before. Another request may have changed the
# row since. So the row is locked (SELECT ... FOR UPDATE, which reloads it) and
# the rule decides on the row as it is under the lock:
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
    def self.change(notification, to:)
      raise ArgumentError, "unknown change #{to.inspect}" unless CHANGES.include?(to)

      ActsAsTenant.with_tenant(notification.organisation) do
        notification.with_lock { apply(notification, to) }
      end
      notification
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
