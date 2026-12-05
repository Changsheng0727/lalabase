# frozen_string_literal: true

require 'rails_helper'

# What: the search of the token inbox (q, Notifications::InboxQuery#search_rows)
#       reaches the ticket of each row by its primary key: the row names its
#       ticket in notifiable_id, and the join reads that one ticket.
# Why:  the search joins tickets on notifications.notifiable_id. A join that
#       cannot use tickets_pkey reads every ticket for each page of a search.
# How:  EXPLAIN of the real relation, with sequential scans and sorts switched
#       off for the transaction, as in inbox_query_index_spec.rb: the question is
#       whether the index CAN serve the join, not which plan the statistics of
#       the moment favour. The tickets table holds a few hundred rows here: on an
#       empty table a scan of the whole index costs as much as a lookup, and the
#       planner took either, depending on the specs that ran before.
RSpec.describe Notifications::InboxQuery, 'index of its search' do
  let(:user) { create(:user) }
  let(:organisation) { create(:organisation) }
  let(:token) { create(:personal_access_token, user: user, organisations: [organisation]) }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, active: true)
      create(:notification, recipient: user, organisation: organisation, state: 'queued')
      project = create(:project, organisation: organisation)
      now = Time.current
      Ticket.insert_all!(Array.new(300) do |index|
        { title: "Platzhalter #{index}", project_id: project.id, organisation_id: organisation.id,
          creator_id: user.id, created_at: now, updated_at: now }
      end)
    end
  end

  # The query reads without a tenant, as #page runs it.
  def plan(**filters)
    connection = ActiveRecord::Base.connection
    ActsAsTenant.without_tenant do
      relation = described_class.new(user: user, reach: token.reach, status: 'all', **filters).relation.limit(50)
      connection.transaction(requires_new: true) do
        connection.execute('SET LOCAL enable_seqscan = off')
        connection.execute('SET LOCAL enable_sort = off')
        connection.select_values("EXPLAIN #{relation.to_sql}").join("\n")
      end
    end
  end

  it 'looks up the ticket of each searched row by the notification subject ID' do
    expect(plan(search: 'needle'))
      .to match(/Index Scan using tickets_pkey on tickets.*\n\s*Index Cond: \(id = notifications\.notifiable_id\)/)
  end
end
