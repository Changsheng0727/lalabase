# frozen_string_literal: true

# Tells the recipients of new inbox rows that the rows are there, after the
# write that made them committed: the banner of an open inbox and the unread
# count, one Notifications::BroadcastService#broadcast_creation per row, under
# the tenant of the rows (the count is read inside it, and the commit may come
# after the caller's tenant ended).
#
# A hint, sent after the commit: a row that cannot be announced (the queue
# database or the cable adapter away for a moment) is reported and never
# raised, and it does not keep the other rows from being told. Raised, the
# failure reached the actor as an unexpected error AFTER the commit: until
# 2026-11-30 a reply to a conversation came back "not sent" although it was
# written, its author sent it again, and whatever the actor had registered
# behind the broadcasts (the live signal of the conversation) never ran. The
# recipient loses nothing but the moment: the row is in the list, and the
# count is right at their next read.
#
# It lives outside the actors on purpose: an actor does not rescue
# StandardError itself (the failure mapping has one place, BaseActor).
#
# Entry point: call
module Notifications
  class AnnounceRows
    def self.call(rows:, organisation:)
      new(rows: rows, organisation: organisation).call
    end

    def initialize(rows:, organisation:)
      @rows = rows
      @organisation = organisation
    end

    def call
      ActsAsTenant.with_tenant(@organisation) do
        @rows.each { |row| announce(row) }
      end
      nil
    end

    private

    def announce(row)
      Notifications::BroadcastService.new(row).broadcast_creation
    rescue StandardError => e
      Rails.error.report(e, handled: true, severity: :warning, source: 'notifications.announce_rows',
                            context: { notification_id: row.id })
    end
  end
end
