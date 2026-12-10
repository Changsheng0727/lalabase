# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261209100000_create_conversation_successor_proposals')

# What:  the migration that makes the table of the successor proposals: one open
#        proposal per conversation (a partial unique index), an index on the
#        conversation, a decision that is empty, accepted or declined, and the
#        foreign keys (gone with the organisation, the conversation and the
#        candidate; who proposed and who decided emptied with their account).
#        Down takes the table away.
# Why:   the partial unique index and the check are what keep a second open
#        proposal and an unknown decision out, whatever a writer forgets.
# How:   a private schema with the three tables the foreign keys name, so the
#        application's own tables are not touched.
RSpec.describe CreateConversationSuccessorProposals, :real_transactions do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:organisation) { '00000000-0000-4000-8000-000000000001' }
  let(:conversation) { '00000000-0000-4000-8000-000000000002' }
  let(:candidate) { '00000000-0000-4000-8000-000000000003' }
  let(:proposer) { '00000000-0000-4000-8000-000000000004' }

  before do
    @search_path = connection.schema_search_path
    @schema = "successor_proposals_#{SecureRandom.hex(6)}"
    connection.execute("CREATE SCHEMA #{connection.quote_table_name(@schema)}")
    connection.schema_search_path = @schema
    connection.execute(<<~SQL)
      CREATE TABLE #{@schema}.organisations (id uuid PRIMARY KEY);
      CREATE TABLE #{@schema}.conversations (id uuid PRIMARY KEY);
      CREATE TABLE #{@schema}.users (id uuid PRIMARY KEY);
      INSERT INTO #{@schema}.organisations (id) VALUES ('#{organisation}');
      INSERT INTO #{@schema}.conversations (id) VALUES ('#{conversation}');
      INSERT INTO #{@schema}.users (id) VALUES ('#{candidate}'), ('#{proposer}');
    SQL
  end

  after do
    connection.schema_search_path = @search_path
    connection.execute("DROP SCHEMA #{connection.quote_table_name(@schema)} CASCADE")
  end

  def table_here?
    count = connection.select_value(<<~SQL.squish)
      SELECT COUNT(*) FROM pg_tables WHERE schemaname = '#{@schema}' AND tablename = 'conversation_successor_proposals'
    SQL
    count.to_i == 1
  end

  def index_definitions
    connection.select_rows(<<~SQL.squish).to_h
      SELECT indexname, indexdef FROM pg_indexes
       WHERE schemaname = '#{@schema}' AND tablename = 'conversation_successor_proposals'
    SQL
  end

  def foreign_keys
    connection.select_rows(<<~SQL.squish).map { |column, table, action| [column, table, action] }.sort
      SELECT a.attname, cl.relname, c.confdeltype
        FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        JOIN pg_namespace n ON n.oid = t.relnamespace
        JOIN pg_class cl ON cl.oid = c.confrelid
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
       WHERE c.contype = 'f' AND n.nspname = '#{@schema}' AND t.relname = 'conversation_successor_proposals'
    SQL
  end

  def insert(decision: nil)
    connection.execute(<<~SQL.squish)
      INSERT INTO #{@schema}.conversation_successor_proposals
        (organisation_id, conversation_id, candidate_id, proposed_by_id, decision, created_at, updated_at)
      VALUES ('#{organisation}', '#{conversation}', '#{candidate}', '#{proposer}',
              #{decision ? connection.quote(decision) : 'NULL'}, NOW(), NOW())
    SQL
  end

  it 'makes the table with its indexes, its check and its foreign keys, and takes it away again' do
    migration.migrate(:up)

    expect(table_here?).to be(true)
    definitions = index_definitions
    expect(definitions['index_conversation_successor_proposals_one_open'])
      .to match(/UNIQUE INDEX .* \(conversation_id\) WHERE \(decision IS NULL\)/)
    expect(definitions['index_conversation_successor_proposals_on_conversation_id']).to match(/\(conversation_id\)\z/)
    expect(definitions.keys).to include('index_conversation_successor_proposals_on_candidate_id',
                                        'index_conversation_successor_proposals_on_organisation_id')
    # confdeltype: c cascade, n set null
    expect(foreign_keys).to eq([%w[candidate_id users c], %w[conversation_id conversations c],
                                %w[decided_by_id users n], %w[organisation_id organisations c],
                                %w[proposed_by_id users n]])

    insert
    expect { insert }.to raise_error(ActiveRecord::RecordNotUnique) # a second open proposal
    expect { insert(decision: 'accepted') }.not_to raise_error
    expect { insert(decision: 'declined') }.not_to raise_error
    expect { insert(decision: 'maybe') }.to raise_error(ActiveRecord::StatementInvalid, /conversation_successor_proposals_decision/)

    migration.migrate(:down)
    expect(table_here?).to be(false)
  end
end
