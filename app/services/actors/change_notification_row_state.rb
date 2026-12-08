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
# One row and no bundle by default: a list of notifications shows rows, and a
# client acts on the row it shows. The write runs under the row's organisation
# as tenant, as the web's actor does.
#
# With bundle: true (API 1.22, notifications.bundles) the row stands for its
# subject, as in a list of bundles and in the web's row menu
# (Actors::ChangeNotificationState): "read" and "archive" take every in-app
# notification the person holds about the same subject within the token's reach
# along, "unread" flips only the named row back. The whole bundle is locked
# before any member changes, by ONE statement in id order
# (Notifications::SubjectBundle.lock, the lock of the web's actors), so two
# actions on different members of a bundle cannot wait for each other. A member
# keeps the rules of the single row: an archived one stays archived under
# "read". The result then says what the write found and left (Result#bundle).
module Actors
  class ChangeNotificationRowState < BaseActor
    CHANGES = %i[read unread archive].freeze

    # The result of this actor. With bundle: true a success carries #bundle:
    # { total:, unread:, unread_before: }, the rows about the subject that are in
    # the inbox after the write, how many of them are unread, and how many were
    # unread before it. nil for a single row and for a failure.
    class Result < BaseActor::Result
      attr_reader :bundle

      def initialize(bundle: nil, **)
        super(**)
        @bundle = bundle
      end
    end

    # @param id [String] the notification, as the client names it
    # @param reach [PersonalAccessToken::Reach] what the token reaches
    # @param change [Symbol] one of CHANGES
    # @param bundle [Boolean] whether the row stands for its subject
    def initialize(id:, reach:, change:, current_user:, bundle: false)
      super()
      @id = id
      @reach = reach
      @change = change
      @current_user = current_user
      @bundled = bundle
    end

    def record
      @notification
    end

    def perform
      raise ActorError.new("unknown change #{@change.inspect}", code: :invalid_input) unless CHANGES.include?(@change)

      ActsAsTenant.without_tenant do
        visible = Notifications::InboxQuery.relation(user: current_user, reach: @reach, status: 'all',
                                                     include_archived: true)
        @bundled ? lock_bundle(visible) : (@notification = visible.lock.find_by(id: @id))
        raise ActorError.new('notification not found', code: :not_found) unless @notification

        ActsAsTenant.with_tenant(@notification.organisation) { @bundled ? apply_to_bundle : apply }
      end
    end

    private

    def success(resource)
      Result.new(success: true, resource: resource, bundle: @bundle)
    end

    # The row and the rows about its subject, locked together; the row is read
    # through the locked set, as it is under the lock.
    def lock_bundle(visible)
      @members = Notifications::SubjectBundle.lock(visible: visible, chosen: visible.where(id: @id))
      @notification = @members.find_by(id: @id)
    end

    def apply
      case @change
      when :read then @notification.mark_as_read!
      when :archive then @notification.archive! unless @notification.state_archived?
      when :unread then @notification.mark_as_unread! if @notification.state_read?
      end
    end

    # The named row first, by the rule of the single row (callbacks, signal),
    # then the other members in bulk (Notification.bulk_transition!).
    def apply_to_bundle
      unread_before = @members.unread.count
      apply
      case @change
      when :read then @members.unread.bulk_transition!(state: 'read', read_at: Time.current)
      when :archive then @members.inbox.bulk_transition!(state: 'archived', archived_at: Time.current)
      end
      @bundle = { total: @members.inbox.count, unread: @members.unread.count, unread_before: unread_before }
    end
  end
end
