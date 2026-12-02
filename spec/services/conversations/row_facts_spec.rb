# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::RowFacts, what a row of an inbox list says about the conversation it
#       reports: the title or the others in it, and the last message with its author.
# Why:  the two inbox lists name a conversation row by its conversation for the people in
#       it. That reads a conversation, so it reads only through the rule
#       (Conversation.visible_to, ConversationPost.visible_to): somebody who no longer reads
#       the conversation gets no fact, and the row is titled by its event as before.
#       Pinned as well: nothing while conversations are switched off, the tenant of each
#       organisation (also from inside the tenant-free read of the inbox above the
#       organisations), no rich body, and a cost per organisation, never per row.
RSpec.describe Conversations::RowFacts, :ci_guard, :conversations_on do
  let(:reader) { create(:user, first_name: 'Lea', last_name: 'Leser') }
  let(:author) { create(:user, first_name: 'Kai', last_name: 'Kollege') }
  let(:third) { create(:user, first_name: 'Pia', last_name: 'Dritte') }
  let(:north) { create(:organisation, name: 'Nordwind GmbH') }
  let(:south) { create(:organisation, name: 'Suedhang AG') }

  after { ActsAsTenant.current_tenant = nil }

  def conversation_row(organisation = north, recipient: reader, by: author, title: 'Budget Nord GmbH')
    Prosopite.pause { conversation_notification_row(organisation: organisation, recipient: recipient, author: by, title: title) }
  end

  def write(conversation, user, body)
    Prosopite.pause do
      ActsAsTenant.with_tenant(conversation.organisation) do
        create(:conversation_post, conversation: conversation, organisation: conversation.organisation, user: user, body: body)
      end
    end
  end

  def facts(rows, user: reader)
    described_class.call(user: user, notifications: rows)
  end

  it 'names a conversation by its title, and one without a title by the others in it' do
    titled_row, titled = conversation_row
    untitled_row, untitled = conversation_row(title: nil)
    Prosopite.pause { ActsAsTenant.with_tenant(north) { take_part_in(untitled, third) } }

    answer = facts([titled_row, untitled_row])

    expect(answer.fetch(titled.id).title).to eq('Budget Nord GmbH')
    expect(answer.fetch(untitled.id).title).to be_nil
    expect(answer.fetch(untitled.id).others.map(&:first_name)).to contain_exactly('Kai', 'Pia')
    expect(answer.fetch(untitled.id).others).not_to include(reader)
  end

  it "gives the newest message, the reader's own as own, somebody else's with its author" do
    row, conversation = conversation_row
    write(conversation, reader, 'Meine Antwort')
    expect(facts([row]).fetch(conversation.id)).to have_attributes(last_line: 'Meine Antwort', own: true, last_author: reader)

    write(conversation, author, 'Seine Antwort')
    expect(facts([row]).fetch(conversation.id)).to have_attributes(last_line: 'Seine Antwort', own: false, last_author: author)
  end

  it 'skips a system entry and cuts a long message in the database, with a mark where it was cut' do
    row, conversation = conversation_row
    write(conversation, author, 'Vor dem Eintrag')
    Prosopite.pause do
      ActsAsTenant.with_tenant(north) { create(:conversation_post, :system, conversation: conversation, organisation: north, user: author) }
    end
    expect(facts([row]).fetch(conversation.id).last_line).to eq('Vor dem Eintrag')

    write(conversation, author, 'Okapi ' * 60)
    line = facts([row]).fetch(conversation.id).last_line
    expect(line.length).to eq(ConversationPost::LAST_LINE_LENGTH)
    expect(line).to start_with('Okapi Okapi').and end_with('…')

    exact = 'x' * ConversationPost::LAST_LINE_LENGTH
    write(conversation, author, exact)
    expect(facts([row]).fetch(conversation.id).last_line).to eq(exact)
  end

  # Review round 6 (finding 4): the cut never splits what the reader sees as one character
  # (a flag, an emoji joined from several, a letter with a combining accent).
  it 'cuts between characters as the reader sees them, never inside one' do
    keep = ConversationPost::LAST_LINE_LENGTH - 2
    characters = ["\u{1F1E9}\u{1F1EA}", "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}", "e\u0301"]
    rows = characters.each_with_index.map do |character, n|
      row, conversation = conversation_row(title: "Zeichen #{n}")
      write(conversation, author, "#{'a' * keep}#{character}#{'b' * 20}")
      [row, conversation]
    end

    answer = facts(rows.map(&:first))

    rows.each { |pair| expect(answer.fetch(pair.last.id).last_line).to eq("#{'a' * keep}…") }
  end

  # Review round 5 (finding 7): the newest message is the one with the highest position,
  # whatever its clock says (CLAUDE.md, "The order of a conversation's posts").
  it 'takes the newest message by its position, not by its time' do
    row, conversation = conversation_row
    write(conversation, author, 'Erste')
    second = write(conversation, author, 'Zweite')
    Prosopite.pause { ActsAsTenant.with_tenant(north) { second.update_columns(created_at: 1.day.ago, updated_at: 1.day.ago) } }

    expect(facts([row]).fetch(conversation.id).last_line).to eq('Zweite')
  end

  # Review round 5 (finding 5b): a blank title, written past the model, is no title.
  it 'takes a blank title for no title' do
    row, conversation = conversation_row
    Prosopite.pause { ActsAsTenant.with_tenant(north) { conversation.update_columns(title: '  ') } }

    expect(facts([row]).fetch(conversation.id).title).to be_nil
  end

  # Review round 5 (finding 1): the newest message of a conversation is one row read through
  # the index of its positions, not a sort of its whole history: the list asks this on every
  # draw. Measured as the rows the statement reads from conversation_posts (EXPLAIN ANALYZE,
  # sequential scans off: the question is whether the read is bounded by the conversations,
  # not which plan the statistics of a small table favour).
  it 'reads one message of each conversation, not its history' do
    rows = Array.new(2) { |n| conversation_row(title: "Lang #{n}") }
    rows.each { |pair| history(pair.last, 25) }

    statement = posts_statement do
      answer = facts(rows.map(&:first))
      expect(answer.values.map(&:last_line)).to eq(['Nachricht 26'] * 2)
    end

    expect(rows_read_from_posts(statement)).to be <= 3 * rows.size
  end

  # Messages at the positions after the first, without their rich body: only the plain
  # mirror is read here.
  def history(conversation, count)
    Prosopite.pause do
      ActsAsTenant.with_tenant(conversation.organisation) do
        ConversationPost.insert_all!(
          (2..(count + 1)).map do |position|
            { organisation_id: conversation.organisation_id, conversation_id: conversation.id, user_id: author.id,
              kind: 'message', origin: 'web', position: position, plain_text_version: "Nachricht #{position}",
              created_at: Time.current, updated_at: Time.current }
          end
        )
      end
    end
  end

  def posts_statement(&)
    statements = []
    record = lambda do |*, payload|
      statements << { sql: payload[:sql], binds: payload[:binds] } if payload[:sql].include?('"conversation_posts"')
    end
    ActiveSupport::Notifications.subscribed(record, 'sql.active_record', &)
    expect(statements.size).to eq(1)
    statements.first
  end

  def rows_read_from_posts(statement)
    connection = ActiveRecord::Base.connection
    explained = connection.transaction(requires_new: true) do
      connection.execute('SET LOCAL enable_seqscan = off')
      connection.exec_query("EXPLAIN (ANALYZE, FORMAT JSON) #{statement[:sql]}", 'EXPLAIN', statement[:binds]).rows.first.first
    end
    plan = explained.is_a?(String) ? JSON.parse(explained) : explained
    nodes = ->(node) { [node, *Array(node['Plans']).flat_map { |child| nodes.call(child) }] }
    nodes.call(plan.first['Plan']).select { |node| node['Relation Name'] == 'conversation_posts' }
         .sum { |node| (node['Actual Rows'] + node.fetch('Rows Removed by Filter', 0)) * node['Actual Loops'] }
  end

  it 'gives no fact for a conversation the reader no longer reads, after it gave one' do
    row, conversation = conversation_row
    other_row, other = conversation_row(title: 'Zweite')
    expect(facts([row, other_row]).keys).to contain_exactly(conversation.id, other.id)

    ActsAsTenant.with_tenant(north) { ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id).delete_all }
    expect(facts([row, other_row]).keys).to eq([other.id])

    Membership.find_by(user: reader, organisation: north).update!(active: false)
    expect(facts([row, other_row])).to eq({})
  end

  it 'reads nothing and answers {} while conversations are switched off' do
    row, conversation = conversation_row
    expect(facts([row])).to have_key(conversation.id)

    switch_conversations(on: false)
    statements = capture_sql { expect(facts([row])).to eq({}) }
    expect(statements).to eq([])
  end

  it 'reads no row that is not about a conversation, and nothing for an empty list' do
    reader
    expect(capture_sql { expect(facts([])).to eq({}) }).to eq([])
    ticket_row = Prosopite.pause do
      ActsAsTenant.with_tenant(north) do
        create(:membership, user: reader, organisation: north, active: true)
        project = create(:project, organisation: north)
        create(:notification, recipient: reader, organisation: north, project: project,
                              notifiable: create(:ticket, project: project), event_type: 'ticket_commented', channel: 'in_app')
      end
    end
    expect(capture_sql { expect(facts([ticket_row])).to eq({}) }).to eq([])
  end

  it 'reads each organisation under its own tenant, also from inside a tenant-free read, and no rich body' do
    north_row, north_conversation = conversation_row(north)
    south_row, south_conversation = conversation_row(south, title: 'Sued')
    tenants = []
    tables = []
    # Every table a statement names behind FROM or JOIN (the newest message reads the posts
    # inside a FROM (...) of its own).
    record = lambda do |*, payload|
      named = payload[:sql].scan(/(?:FROM|JOIN) "(conversations|conversation_posts|conversation_participants|action_text_rich_texts)"/).flatten
      next if named.empty?

      tables.concat(named)
      tenants << ActsAsTenant.current_tenant if named.any? { |table| table.start_with?('conversation') }
    end

    # The inbox above the organisations reads its rows in one tenant-free read and asks for
    # the facts inside it (AllInboxesController#load_list). Only the facts' own statements
    # are recorded: the read's counts are its own.
    answer = nil
    Notifications::InboxQuery.reading(user: reader, reach: PersonalAccessToken::Reach.for_person(reader)) do
      ActiveSupport::Notifications.subscribed(record, 'sql.active_record') { answer = facts([north_row, south_row]) }
    end

    expect(answer.keys).to contain_exactly(north_conversation.id, south_conversation.id)
    expect(tenants.uniq).to contain_exactly(north, south)
    expect(tables).to include('conversations', 'conversation_posts', 'conversation_participants')
    expect(tables).not_to include('action_text_rich_texts')
  end

  it 'reads as many statements for ten rows as for two, and a fixed number more for a second organisation' do
    rows = Array.new(2) { |n| conversation_row(title: "Gespraech #{n}").first }
    facts(rows) # warm-up
    with_two = capture_sql { facts(rows) }.size

    rows += Array.new(8) { |n| conversation_row(title: "Gespraech #{n + 2}").first }
    with_ten = capture_sql { expect(facts(rows).size).to eq(10) }.size
    expect(with_ten).to eq(with_two)

    rows += Array.new(3) { |n| conversation_row(south, title: "Sued #{n}").first }
    with_two_organisations = capture_sql { expect(facts(rows).size).to eq(13) }.size
    rows += Array.new(5) { |n| conversation_row(south, title: "Sued #{n + 3}").first }
    expect(capture_sql { facts(rows) }.size).to eq(with_two_organisations)
    expect(with_two_organisations - with_ten).to be <= 5
  end
end
