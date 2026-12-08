# frozen_string_literal: true

# For specs where two connections race: is THIS backend waiting for a lock?
# Asked by its pid, never as "the first waiter of the database" (LIMIT 1):
# another backend of the same test database may wait at the same moment
# (it turned a whole guard run red on 2026-12-04). And never a sleep of a
# guessed length: on a slow machine the second run has not reached the lock
# yet, and the spec passes without having raced.
module LockWaits
  def backend_pid
    ActiveRecord::Base.connection.select_value('SELECT pg_backend_pid()')
  end

  # True once the backend waits for a lock, false when it did not within
  # `within` seconds (it never needed one, or it already finished).
  def waiting_for_lock?(pid, within: 10)
    sql = ActiveRecord::Base.sanitize_sql_array(
      ["SELECT count(*) FROM pg_stat_activity WHERE pid = ? AND wait_event_type = 'Lock'", pid]
    )
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
    loop do
      return true if ActiveRecord::Base.connection.select_value(sql).to_i.positive?
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.01
    end
  end
end

RSpec.configure do |config|
  config.include LockWaits
end
