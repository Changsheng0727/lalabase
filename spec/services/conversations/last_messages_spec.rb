# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::LastMessages, the newest message of each of some conversations as a
#       list names it: its text cut to one line, its author, and whether the reader wrote it.
# Why:  every list that names the last message of a conversation reads it here (today the
#       list of the conversations). A line is text of a conversation, so it is read only
#       through the rule (ConversationPost.visible_to): somebody who does not read a
#       conversation gets no line of it, whatever ids the caller hands in. Pinned as well:
#       which message is the newest (by position, a system entry is none), the cut, that
#       the read takes one message of each conversation and not its history, that the cost
#       does not grow with the number of conversations, and that nothing is read for nobody
#       or for no conversation.
RSpec.describe Conversations::LastMessages, :ci_guard do
  let(:reader) { create(:user, first_name: 'Lea', last_name: 'Leser') }
  let(:author) { create(:user, first_name: 'Kai', last_name: 'Kollege') }
  let(:organisation) { create(:organisation, name: 'Nordwind GmbH') }

  after { ActsAsTenant.current_tenant = nil }

  def conversation_with(*people, title: 'Budget-Giraffe')
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        create(:conversation, organisation: organisation, creator: people.first, title: title)
          .tap { |conversation| people.each { |person| take_part_in(conversation, person) } }
      end
    end
  end

  def write(conversation, user, body)
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        create(:conversation_post, conversation: conversation, organisation: organisation, user: user, body: body)
      end
    end
  end

  def lines(conversations, user: reader)
    ActsAsTenant.with_tenant(organisation) do
      described_class.call(user: user, conversation_ids: conversations.map(&:id))
    end
  end

  it "gives the newest message of each conversation, the reader's own as own, another's with its author" do
    theirs = conversation_with(author, reader)
    mine = conversation_with(author, reader, title: 'Zweite')
    write(theirs, reader, 'Meine Frage')
    write(theirs, author, 'Seine Antwort')
    write(mine, author, 'Seine Frage')
    write(mine, reader, 'Meine Antwort')

    answer = lines([theirs, mine])

    expect(answer.keys).to contain_exactly(theirs.id, mine.id)
    expect(answer.fetch(theirs.id)).to have_attributes(text: 'Seine Antwort', author: author, own: false)
    expect(answer.fetch(mine.id)).to have_attributes(text: 'Meine Antwort', author: reader, own: true)
  end

  it 'gives no line of a conversation the reader does not read, beside one they do' do
    read = conversation_with(author, reader)
    closed = conversation_with(author, title: 'Ohne mich')
    write(read, author, 'Fuer beide')
    write(closed, author, 'Nur fuer mich')

    expect(lines([read, closed]).keys).to eq([read.id])
    # The same ids for the author, who reads both: the missing line is the rule's doing.
    expect(lines([read, closed], user: author).keys).to contain_exactly(read.id, closed.id)

    Membership.find_by(user: reader, organisation: organisation).update!(active: false)
    expect(lines([read, closed])).to eq({})
  end

  it 'has no line for a conversation without a message, and no author once the account is erased' do
    silent = conversation_with(author, reader)
    spoken = conversation_with(author, reader, title: 'Zweite')
    write(spoken, author, 'Noch da')
    expect(lines([silent, spoken]).fetch(spoken.id)).to have_attributes(text: 'Noch da', author: author)

    Prosopite.pause { author.soft_delete! }
    answer = lines([silent, spoken])

    expect(answer.keys).to eq([spoken.id])
    expect(answer.fetch(spoken.id)).to have_attributes(text: 'Noch da', author: nil, own: false)
  end

  it 'cuts a long message to one line and says so with an ellipsis' do
    conversation = conversation_with(author, reader)
    write(conversation, author, 'Okapi ' * 60)

    text = lines([conversation]).fetch(conversation.id).text

    expect(text.length).to eq(ConversationPost::LAST_LINE_LENGTH)
    expect(text).to start_with('Okapi Okapi').and end_with('…')
  end

  it 'skips a system entry, and leaves a message of exactly the full length whole' do
    conversation = conversation_with(author, reader)
    write(conversation, author, 'Vor dem Eintrag')
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        create(:conversation_post, :system, conversation: conversation, organisation: organisation, user: author)
      end
    end
    expect(lines([conversation]).fetch(conversation.id).text).to eq('Vor dem Eintrag')

    exact = 'x' * ConversationPost::LAST_LINE_LENGTH
    write(conversation, author, exact)
    expect(lines([conversation]).fetch(conversation.id).text).to eq(exact)
  end

  # The cut never splits what the reader sees as one character (a flag, an emoji joined
  # from several, a letter with a combining accent).
  it 'cuts between characters as the reader sees them, never inside one' do
    keep = ConversationPost::LAST_LINE_LENGTH - 2
    characters = ["\u{1F1E9}\u{1F1EA}", "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}", "e\u0301"]
    conversations = characters.each_with_index.map do |character, n|
      conversation_with(author, reader, title: "Zeichen #{n}")
        .tap { |conversation| write(conversation, author, "#{'a' * keep}#{character}#{'b' * 20}") }
    end

    answer = lines(conversations)

    conversations.each { |conversation| expect(answer.fetch(conversation.id).text).to eq("#{'a' * keep}…") }
  end

  # The newest message is the one with the highest position, whatever its clock says.
  it 'takes the newest message by its position, not by its time' do
    conversation = conversation_with(author, reader)
    write(conversation, author, 'Erste')
    second = write(conversation, author, 'Zweite')
    Prosopite.pause { ActsAsTenant.with_tenant(organisation) { second.update_columns(created_at: 1.day.ago, updated_at: 1.day.ago) } }

    expect(lines([conversation]).fetch(conversation.id).text).to eq('Zweite')
  end

  # The newest message of a conversation is one row read through the index of its
  # positions, not a sort of its whole history: a list asks this on every draw. Measured as
  # the rows the statement reads from conversation_posts (EXPLAIN ANALYZE, sequential scans
  # off: the question is whether the read is bounded by the conversations, not which plan
  # the statistics of a small table favour).
  it 'reads one message of each conversation, not its history' do
    conversations = Array.new(2) { |n| conversation_with(author, reader, title: "Lang #{n}") }
    conversations.each do |conversation|
      write(conversation, author, 'Nachricht 1')
      history(conversation, 25)
    end

    statement = posts_statement do
      expect(lines(conversations).values.map(&:text)).to eq(['Nachricht 26'] * 2)
    end

    expect(rows_read_from_posts(statement)).to be <= 3 * conversations.size
  end

  # Messages at the positions after the first, without their rich body: only the plain
  # mirror is read here.
  def history(conversation, count)
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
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

  it 'reads with the same number of statements for one conversation and for six' do
    conversations = Array.new(6) do |index|
      conversation_with(author, reader, title: "Nummer #{index}").tap { |conversation| write(conversation, author, "Text #{index}") }
    end

    one = capture_sql { expect(lines(conversations.first(1)).size).to eq(1) }
    six = capture_sql { expect(lines(conversations).size).to eq(6) }

    expect(six.size).to eq(one.size)
    expect(one.size).to be <= 2
  end

  it 'reads nothing for nobody and for no conversation' do
    conversation = conversation_with(author, reader)
    write(conversation, author, 'Hallo')
    expect(lines([conversation])).to have_key(conversation.id)

    expect(capture_sql { expect(lines([conversation], user: nil)).to eq({}) }).to eq([])
    expect(capture_sql { expect(lines([])).to eq({}) }).to eq([])
  end
end
