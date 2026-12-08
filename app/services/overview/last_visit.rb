# frozen_string_literal: true

# From when the overview widget "Seit dem letzten Besuch" counts, for one person in one
# organisation (Overview::SinceLastVisit; plan of the overview, section 5.6). Two stamps are
# kept in the person's preferences (User::PreferenceStore#overview_visit):
#
#   last_view    when the overview was last opened, written at most every WRITE_EVERY
#   shown_since  the moment the widget counts from
#
# On a visit, a `last_view` at least AWAY_AFTER old becomes `shown_since`: the person was away, so
# what happened since they last looked is what is new. A visit within AWAY_AFTER of the one
# before moves nothing but `last_view`. So the list stays the same through a working day and
# moves the next morning; a widget that counted from the last page view would be empty after
# every reload.
#
# The widget never looks further back than MAX_AGE. Without a stamp (a first visit, and every
# visit until the person was away once) it counts from `fallback`, the daily cutoff of
# Dashboard::DailyBriefing.
#
# A stamp that cannot be read, or that lies in the future, counts as none.
#
# Entry point: since, record!
module Overview
  class LastVisit
    AWAY_AFTER = 8.hours
    WRITE_EVERY = 15.minutes
    MAX_AGE = 14.days

    def initialize(user:, organisation:, fallback:, now: Time.current)
      @user = user
      @organisation = organisation
      @fallback = fallback
      @now = now
    end

    # The moment the widget counts from.
    def since
      [shown_since || fallback, now - MAX_AGE].max
    end

    # Notes this visit. Called once per page of the overview, before the widgets are drawn; a
    # preview of a widget (the editor) reads `since` and notes nothing.
    def record!
      seen = last_view
      return if seen && seen > now - WRITE_EVERY

      shown = seen && seen <= now - AWAY_AFTER ? seen : shown_since
      store.write_overview_visit(organisation, { 'shown_since' => shown&.iso8601, 'last_view' => now.iso8601 }.compact)
    end

    private

    attr_reader :user, :organisation, :fallback, :now

    def store
      user.preference_store
    end

    def shown_since
      stamp('shown_since')
    end

    def last_view
      stamp('last_view')
    end

    def stamp(key)
      value = store.overview_visit(organisation)[key]
      time = value.is_a?(String) ? Time.zone.iso8601(value) : nil
      time if time && time <= now
    rescue ArgumentError
      nil
    end
  end
end
