# frozen_string_literal: true

# The one way a spec asks PostgreSQL how it would run a statement (EXPLAIN).
#
# A plan spec asks whether an index CAN serve a statement, not which plan the
# statistics of the moment favour. Two things decide the answer besides the SQL:
#
# * The escape hatches. With sequential scans and sorts allowed, a table of a few
#   rows is read whole and the question is never asked. They are switched off
#   (penalties, not bans: where nothing else exists Postgres still scans or sorts).
# * The statistics. The planner estimates a table from the rows per page it
#   recorded at the last ANALYZE, times the pages the table has now. A long run
#   rolls back thousands of inserts, so a table has pages and no live rows; an
#   ANALYZE then (autovacuum, or another spec) records zero rows per page, and
#   from there the planner takes the table for one row whatever the example
#   inserted. A lookup by key and a read of the whole index then cost the same,
#   and the plan is a coin toss: inbox_query_search_index_spec.rb was red that way
#   in CI on 2026-12-07, its tickets estimated at one row beside 300 inserted.
#
# So the tables the statement reads are analyzed first, inside the example's
# transaction: ANALYZE counts the rows the transaction itself inserted, and the
# estimate comes from this example's data and from no run before it. `analyze:`
# is required: a plan spec names the tables whose statistics it relies on (an
# empty list says on purpose that it relies on none).
#
# Everything runs in a savepoint that is rolled back: the switches end with it,
# and so do the statistics rows ANALYZE wrote. (The row and page counts in
# pg_class are written in place and stay; they then describe the example's data,
# which is nearer the truth than the zero they may replace.)
#
# Guard: spec/architecture/query_plans_spec.rb (the coin toss, reproduced, and no
# EXPLAIN outside this file).
module QueryPlans
  ESCAPE_HATCHES = %w[enable_seqscan enable_sort].freeze

  # => the plan as text, one line per node line. `statement`: SQL or a relation.
  # `costs: false` leaves the cost numbers out (EXPLAIN (COSTS OFF)).
  def query_plan(statement, analyze:, costs: true, binds: [])
    explain = costs ? 'EXPLAIN' : 'EXPLAIN (COSTS OFF)'
    explained(explain, statement, analyze: analyze, binds: binds).map(&:first).join("\n")
  end

  # => the plan of EXPLAIN (ANALYZE, FORMAT JSON) as parsed JSON: the statement
  # runs, and the nodes carry the rows they actually read.
  def query_plan_run(statement, analyze:, binds: [])
    value = explained('EXPLAIN (ANALYZE, FORMAT JSON)', statement, analyze: analyze, binds: binds).first.first
    value.is_a?(String) ? JSON.parse(value) : value
  end

  private

  def explained(explain, statement, analyze:, binds:)
    connection = ActiveRecord::Base.connection
    sql = statement.respond_to?(:to_sql) ? statement.to_sql : statement
    rows = nil
    connection.transaction(requires_new: true) do
      Array(analyze).each { |table| connection.execute("ANALYZE #{connection.quote_table_name(table)}") }
      ESCAPE_HATCHES.each { |setting| connection.execute("SET LOCAL #{setting} = off") }
      rows = connection.exec_query("#{explain} #{sql}", 'EXPLAIN', binds).rows
      raise ActiveRecord::Rollback
    end
    rows
  end
end

RSpec.configure { |config| config.include QueryPlans }
