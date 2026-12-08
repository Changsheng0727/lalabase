# frozen_string_literal: true

# One ticket is one inbox row. This is the ONE place that says what a bundle is,
# for the lists that draw one row per subject and for the actions that take the
# rows of a subject along.
#
# The list side (.listed, .count, .sizes, .sizes_where): among the rows a list shows, one row per
# subject (notifiable_type, notifiable_id). Asked by the web inbox
# (Inbox::MasterListPresenter) and by the token inbox
# (Notifications::InboxQuery, bundle: 'subject'), so the two cannot drift: which
# row speaks for a bundle, where the bundle stands, and what its counts count.
# The caller narrows the rows first (rights, status, filters); a bundle never
# holds a row the list would not show.
#
# The write side (.visible, .lock): an action on a row takes every in-app
# notification the person holds about the same subject along. It locks them for
# the action on a single row (Actors::ChangeNotificationState,
# Actors::ChangeNotificationRowState with bundle: true) and for the bulk bar
# (Actors::ChangeNotificationStates).
#
# The web's rows are the ones the person may see (Notification.accessible_for)
# in the organisation that is NAMED, not read from the ambient tenant: the inbox
# above the organisations has none of its own. The caller runs under the
# tenant of that organisation.
#
# Entry point: listed, count, sizes, sizes_where, lock
module Notifications
  class SubjectBundle
    SUBJECT_SQL = 'notifications.notifiable_type, notifications.notifiable_id'

    class << self
      # One row per subject among `rows`: the representative of each bundle, as
      # a relation of whole notifications that also answer bundle_arrived_at.
      #
      # The representative is the notification whose latest event HAPPENED last
      # (Notification#happened_at), so its line says what the subject's newest
      # event was. The bundle stands where the newest ARRIVAL among its rows
      # stands (last_event_at, the order of every list): a row the fanout wrote
      # late puts its subject on top, though an older row may speak for it.
      # Newest arrival first, then the id: the rule of Notification.recent, for
      # a bundle. Ordered on the narrow side of the join.
      def listed(rows)
        bundles = representatives(rows).arel.as('bundles')
        notifications = Notification.arel_table
        # An inner join by id, so the list reads no row `rows` does not hold.
        Notification.joins(notifications.join(bundles).on(bundles[:id].eq(notifications[:id])).join_sources)
                    .select(notifications[Arel.star], bundles[:bundle_arrived_at])
                    .order(bundles[:bundle_arrived_at].desc, bundles[:id].desc)
      end

      # How many subjects `rows` are about: the number of bundles .listed answers,
      # counted without building them.
      def count(rows)
        rows.reorder(nil).distinct.count(Arel.sql("(#{SUBJECT_SQL})"))
      end

      # { [notifiable_type, notifiable_id] => count } over `rows`: the size of
      # every bundle. reorder(nil) removes any ORDER BY columns that would
      # otherwise have to go into the GROUP BY clause (Postgres error).
      def sizes(rows)
        rows.reorder(nil).group(:notifiable_type, :notifiable_id).count
      end

      # { [notifiable_type, notifiable_id] => [count, count where `condition`] }
      # over `rows`: the size of every bundle and how many of its rows meet
      # `condition` (an Arel node over the row's columns), in one grouped query.
      def sizes_where(rows, condition)
        rows.reorder(nil).group(:notifiable_type, :notifiable_id)
            .pluck(:notifiable_type, :notifiable_id, Arel.star.count, Arel.star.count.filter(condition))
            .to_h { |type, id, all, matching| [[type, id], [all, matching]] }
      end

      # Every notification of `user` in `organisation` they may see, all channels.
      def visible(user:, organisation:)
        user.notifications
            .where(organisation_id: organisation.id)
            .accessible_for(user, organisation)
      end

      # Locks `chosen` (rows within `visible`) and the in-app notifications about
      # their subjects, and answers the locked rows as a relation within `visible`.
      #
      # The whole set is locked before any member changes, by ONE statement in id
      # order, for every caller. Otherwise two actions on different members of a
      # bundle each hold their own row and wait for the other's. A notification
      # that arrives after the lock belongs to the next action.
      #
      # Runs inside the caller's transaction.
      def lock(visible:, chosen:)
        subjects = chosen.reorder(nil).distinct.pluck(:notifiable_type, :notifiable_id)
        whole = subjects.group_by(&:first).reduce(chosen) do |rows, (type, pairs)|
          rows.or(visible.channel_in_app.where(notifiable_type: type, notifiable_id: pairs.map(&:last)))
        end
        visible.where(id: whole.reorder(:id).lock.pluck(:id))
      end

      private

      # DISTINCT ON: one representative per subject, the row whose latest event
      # happened last; ORDER BY must lead with the DISTINCT columns. The id only
      # makes the choice stable between rows of the same moment. The window runs
      # before DISTINCT ON, over every row of the bundle: bundle_arrived_at is
      # the bundle's newest arrival.
      # Only the id and the window: this sort runs over every row of the list
      # and no LIMIT reaches into it, so whole rows (the payload with them)
      # would make it wide. .listed joins the rows of its bundles back.
      def representatives(rows)
        rows.reorder(nil)
            .select(Arel.sql("DISTINCT ON (#{SUBJECT_SQL}) notifications.id, " \
                             "MAX(notifications.last_event_at) OVER (PARTITION BY #{SUBJECT_SQL}) AS bundle_arrived_at"))
            .order(Arel.sql("#{SUBJECT_SQL}, #{Notification::HAPPENED_AT_SQL} DESC, notifications.id DESC"))
      end
    end
  end
end
