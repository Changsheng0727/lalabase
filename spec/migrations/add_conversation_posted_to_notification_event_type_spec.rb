# frozen_string_literal: true

require 'rails_helper'
require 'timeout'
require Rails.root.join('db/migrate/20261129120000_add_conversation_posted_to_notification_event_type')

# Concurrent builds cannot run inside a fixture transaction. A private schema
# supplies the pre-migration table and enum without touching the app's index.
RSpec.describe AddConversationPostedToNotificationEventType, :ci_guard, :real_transactions do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:index_name) { described_class::INDEX_NAME }

  before do
    @search_path = connection.schema_search_path
    @schema = "conversation_index_#{SecureRandom.hex(6)}"
    connection.execute("CREATE SCHEMA #{connection.quote_table_name(@schema)}")
    connection.schema_search_path = @schema
    connection.execute("CREATE TYPE notification_event_type AS ENUM ('tickets_bulk_deleted')")
    connection.execute(<<~SQL)
      CREATE TABLE notifications (
        recipient_id uuid, notifiable_id uuid, notifiable_type text, channel text, state text
      )
    SQL
  end

  after do
    connection.schema_search_path = @search_path
    connection.execute("DROP SCHEMA #{connection.quote_table_name(@schema)} CASCADE")
  end

  def index_state
    connection.select_one(<<~SQL)
      SELECT indexrelid::bigint AS oid, indisvalid, indisready
      FROM pg_index WHERE indexrelid = to_regclass(#{connection.quote(index_name)})
    SQL
  end

  def separate_connection
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    options = config.slice(:host, :port, :password).merge(dbname: config[:database], user: config[:username]).compact
    PG.connect(**options).tap { |pg| pg.exec("SET search_path TO #{pg.quote_ident(@schema)}") }
  end

  def interrupt_build
    blocker = separate_connection
    builder = separate_connection
    blocker.exec('BEGIN')
    blocker.exec('LOCK TABLE notifications IN ROW EXCLUSIVE MODE')
    worker = Thread.new do
      builder.exec(<<~SQL)
        CREATE UNIQUE INDEX CONCURRENTLY #{builder.quote_ident(index_name)}
        ON notifications (recipient_id, notifiable_id)
        WHERE notifiable_type = 'Conversation' AND channel = 'in_app'
          AND state IN ('queued', 'sent', 'delivered')
      SQL
    rescue PG::QueryCanceled
      :cancelled
    end

    Prosopite.pause do
      Timeout.timeout(10) do
        sleep 0.01 until index_state
      end
    end
    connection.execute("SELECT pg_cancel_backend(#{builder.backend_pid})")
    raise 'concurrent index build did not stop' unless worker.join(10)

    expect(worker.value).to eq(:cancelled)
  ensure
    blocker&.exec('ROLLBACK')
    if worker&.alive?
      builder.cancel
      worker.join(10)
    end
    blocker&.close
    builder&.close
  end

  it 'replaces an interrupted, non-enforcing index on retry and enforces uniqueness' do
    interrupt_build
    expect(index_state).to include('indisvalid' => false, 'indisready' => false)

    migration.up

    expect(index_state).to include('indisvalid' => true, 'indisready' => true)
    values = [SecureRandom.uuid, SecureRandom.uuid, 'Conversation', 'in_app', 'queued']
    insert = "INSERT INTO notifications VALUES (#{values.map { |value| connection.quote(value) }.join(', ')})"
    connection.execute(insert)
    expect { connection.execute(insert) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it 'preserves an existing valid index when the migration is retried' do
    migration.up
    original = index_state
    expect(original).to include('indisvalid' => true, 'indisready' => true)

    migration.up

    expect(index_state).to eq(original)
  end
end
