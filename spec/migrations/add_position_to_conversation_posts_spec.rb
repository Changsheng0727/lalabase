# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261130090000_add_position_to_conversation_posts')

# What:  the migration that gives the posts of a conversation their position
#        numbers the rows it finds by the order they had (created_at, then id),
#        sets the counter of each conversation to its newest post, and carries
#        every read mark over from a time to the position that time reached.
#        Down takes the columns away and writes the read times back.
# Why:   the three tables are empty on an instance that has conversations
#        switched off, but a development or staging database holds rows, and
#        the column is not null and unique: a wrong numbering there is either a
#        failed migration or a conversation in another order than before.
# How:   a private schema with the three tables as they stood before, so the
#        application's own tables are not touched.
RSpec.describe AddPositionToConversationPosts, :ci_guard, :real_transactions do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:noon) { Time.utc(2026, 11, 29, 12, 0, 0) }
  # Two conversations; ids chosen so that the order by id is known.
  let(:budget) { '00000000-0000-4000-8000-000000000001' }
  let(:offer) { '00000000-0000-4000-8000-000000000002' }

  before do
    @search_path = connection.schema_search_path
    @schema = "conversation_positions_#{SecureRandom.hex(6)}"
    connection.execute("CREATE SCHEMA #{connection.quote_table_name(@schema)}")
    connection.schema_search_path = @schema
    connection.execute(<<~SQL)
      CREATE TABLE conversations (id uuid PRIMARY KEY, last_post_at timestamp(6));
      CREATE TABLE conversation_posts (id uuid PRIMARY KEY, conversation_id uuid NOT NULL, created_at timestamp(6) NOT NULL);
      CREATE INDEX index_conversation_posts_on_conversation_id_and_created_at ON conversation_posts (conversation_id, created_at);
      CREATE TABLE conversation_participants (id uuid PRIMARY KEY, conversation_id uuid NOT NULL, last_read_at timestamp(6));
    SQL
    [budget, offer].each { |id| connection.execute("INSERT INTO conversations (id) VALUES ('#{id}')") }
  end

  after do
    connection.schema_search_path = @search_path
    connection.execute("DROP SCHEMA #{connection.quote_table_name(@schema)} CASCADE")
  end

  def post_row(id, conversation, at)
    connection.execute(<<~SQL.squish)
      INSERT INTO conversation_posts (id, conversation_id, created_at)
      VALUES ('00000000-0000-4000-9000-#{id.to_s.rjust(12, '0')}', '#{conversation}', #{connection.quote(at)})
    SQL
  end

  def participant_row(id, conversation, read_at)
    connection.execute(<<~SQL.squish)
      INSERT INTO conversation_participants (id, conversation_id, last_read_at)
      VALUES ('00000000-0000-4000-a000-#{id.to_s.rjust(12, '0')}', '#{conversation}', #{connection.quote(read_at)})
    SQL
  end

  def positions(conversation)
    connection.select_rows(<<~SQL.squish).to_h { |id, position| [id.last(2).to_i, position] }
      SELECT id::text, position FROM conversation_posts WHERE conversation_id = '#{conversation}' ORDER BY position
    SQL
  end

  def read_marks
    connection.select_rows('SELECT id::text, last_read_position FROM conversation_participants ORDER BY id')
              .to_h { |id, position| [id.last(2).to_i, position] }
  end

  it 'numbers the posts of each conversation by time and then id, and sets the counter to the newest' do
    post_row(3, budget, noon + 2.minutes)
    post_row(2, budget, noon) # the same instant as post 1: the id decides
    post_row(1, budget, noon)
    post_row(4, offer, noon - 1.hour)

    migration.up

    expect(positions(budget)).to eq(1 => 1, 2 => 2, 3 => 3)
    expect(positions(offer)).to eq(4 => 1)
    expect(connection.select_rows('SELECT id::text, last_post_position FROM conversations ORDER BY id').map(&:last))
      .to eq([3, 1])
  end

  it 'carries a read mark over to the newest position its time had reached' do
    post_row(1, budget, noon)
    post_row(2, budget, noon)
    post_row(3, budget, noon + 2.minutes)
    participant_row(1, budget, nil)                # read nothing
    participant_row(2, budget, noon - 1.minute)    # before the first post
    participant_row(3, budget, noon)               # the instant of two posts: both counted as read
    participant_row(4, budget, noon + 1.hour)      # everything
    participant_row(5, offer, noon)                # a conversation without posts

    migration.up

    expect(read_marks).to eq(1 => 0, 2 => 0, 3 => 2, 4 => 3, 5 => 0)
  end

  it 'holds the position in the schema afterwards' do
    post_row(1, budget, noon)
    migration.up

    expect { connection.execute("INSERT INTO conversation_posts (id, conversation_id, created_at, position) VALUES (gen_random_uuid(), '#{budget}', now(), 1)") }
      .to raise_error(ActiveRecord::RecordNotUnique)
    expect { connection.execute("INSERT INTO conversation_posts (id, conversation_id, created_at) VALUES (gen_random_uuid(), '#{budget}', now())") }
      .to raise_error(ActiveRecord::NotNullViolation)
    expect(connection.index_exists?(:conversation_posts, %i[conversation_id created_at])).to be false
  end

  it 'runs on empty tables' do
    connection.execute('DELETE FROM conversations')

    expect { migration.up }.not_to raise_error
    position = connection.columns(:conversation_posts).find { |column| column.name == 'position' }
    expect(position).to have_attributes(sql_type: 'bigint', null: false)
  end

  it 'takes the columns away again and writes the read times back' do
    post_row(1, budget, noon)
    post_row(2, budget, noon + 2.minutes)
    participant_row(1, budget, noon + 1.minute)
    participant_row(2, budget, nil)
    migration.up
    connection.execute('UPDATE conversation_participants SET last_read_at = NULL')

    migration.down

    expect(connection.column_exists?(:conversation_posts, :position)).to be false
    expect(connection.column_exists?(:conversations, :last_post_position)).to be false
    expect(connection.column_exists?(:conversation_participants, :last_read_position)).to be false
    expect(connection.index_exists?(:conversation_posts, %i[conversation_id created_at])).to be true
    expect(connection.select_values('SELECT last_read_at FROM conversation_participants ORDER BY id'))
      .to eq([noon, nil])
  end
end
