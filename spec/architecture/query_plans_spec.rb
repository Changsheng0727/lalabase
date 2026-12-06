# frozen_string_literal: true

require 'rails_helper'

# What: a plan spec asks PostgreSQL through QueryPlans (spec/support/query_plans.rb),
#       which analyzes the tables the statement reads before it explains; and no
#       spec explains past it.
# Why:  on 2026-12-07 inbox_query_search_index_spec.rb was red in CI with a plan
#       nobody had changed. The tickets table had pages and a recorded zero rows
#       per page (left by rolled-back inserts and an ANALYZE in between), the
#       planner took it for one row beside the 300 the example inserted, and a
#       lookup by key cost what a read of the whole index cost. Which one came out
#       depended on the specs that ran before. A spec that writes its own EXPLAIN
#       is back on those statistics.
# How:  the state of that run, made on purpose: tickets inserted and deleted, an
#       ANALYZE, then 300 live tickets. The control reads the estimate, not a
#       plan: without an analyze of its own the planner takes the table for a row
#       or two (it shows the state is made, else the examples after it would be green
#       for nothing). Which join comes out of that estimate is the coin toss
#       itself, and a control that names it is a coin toss too (a first version
#       of this file was). With the analyze the estimate is the table's, and the
#       join looks the ticket up by key.
RSpec.describe QueryPlans do
  let(:connection) { ActiveRecord::Base.connection }
  let(:user) { create(:user) }
  let(:organisation) { create(:organisation) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  def insert_tickets(count, title)
    now = Time.current
    ActsAsTenant.with_tenant(organisation) do
      Ticket.insert_all!(Array.new(count) do |index|
        { title: "#{title} #{index}", project_id: project.id, organisation_id: organisation.id,
          creator_id: user.id, created_at: now, updated_at: now }
      end)
    end
  end

  let(:statement) do
    <<~SQL.squish
      SELECT tickets.title FROM notifications
      LEFT JOIN tickets ON tickets.id = notifications.notifiable_id
      WHERE notifications.recipient_id = #{connection.quote(user.id)}
    SQL
  end

  let(:lookup_by_key) { /Index Scan using tickets_pkey on tickets.*\n\s*Index Cond: \(id = notifications\.notifiable_id\)/ }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: user, organisation: organisation, state: 'queued')
    end
    # Pages without live rows, recorded: the statistics of the red run.
    insert_tickets(300, 'Weg')
    connection.execute("DELETE FROM tickets WHERE project_id = #{connection.quote(project.id)}")
    connection.execute('ANALYZE tickets')
    insert_tickets(300, 'Da')
  end

  # The counts in pg_class outlive the rollback: leave them as the example's data says,
  # not at the zero this file recorded on purpose.
  after { connection.execute('ANALYZE tickets') }

  describe 'the statistics' do
    # The planner's estimate of the whole table, read from the plan of a statement that
    # reads all of it.
    def estimated_tickets(analyze:)
      query_plan('SELECT id FROM tickets', analyze: analyze)[/on tickets\b.*?rows=(\d+)/, 1].to_i
    end

    # A table the planner takes for a row or two, whatever another spec left committed in it.
    it 'takes the 300 tickets for next to none without an analyze of its own (control)' do
      expect(estimated_tickets(analyze: [])).to be < 10
    end

    it 'counts the tickets the example inserted once the table is analyzed' do
      expect(estimated_tickets(analyze: %w[tickets])).to be >= 300
    end

    it 'looks the ticket up by key once the tables the statement reads are analyzed' do
      expect(query_plan(statement, analyze: %w[notifications tickets])).to match(lookup_by_key)
    end
  end

  describe 'the place' do
    # A string that starts an EXPLAIN statement (its options or the statement interpolated
    # behind it), or a switch of the planner a plan spec sets. Prose that names EXPLAIN (a
    # comment, the title of an example) trips nothing; pin_exact_vector_scans
    # (embedding_sidecar_helpers.rb) switches index scans off for retrieval specs that
    # explain nothing, and is not matched. Not seen: a statement put together from parts.
    let(:explains) { /["'`]\s*EXPLAIN\s*(?:\(|#\{)|SET LOCAL enable_(?:seqscan|sort)\b/ }

    it 'leaves EXPLAIN to QueryPlans in every spec' do
      files = Dir[Rails.root.join('spec/**/*.rb')].map { |path| Pathname(path).relative_path_from(Rails.root).to_s }
      own = ['spec/support/query_plans.rb', 'spec/architecture/query_plans_spec.rb']

      offenders = (files - own).select do |path|
        File.readlines(path).any? { |line| !line.lstrip.start_with?('#') && line.match?(explains) }
      end

      expect(offenders).to eq([])
    end
  end
end
