# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::LastMessages, the newest message of each of some conversations as a
#       list names it: its text cut to one line, its author, and whether the reader wrote it.
# Why:  two lists name the last message of a conversation, the rows of an inbox
#       (Conversations::RowFacts) and the list of the conversations themselves, and both read
#       it here. A line is text of a conversation, so it is read only through the rule
#       (ConversationPost.visible_to): somebody who does not read a conversation gets no line
#       of it, whatever ids the caller hands in. Pinned as well: the cost does not grow with
#       the number of conversations, and nothing is read for nobody or for no conversation.
#       The cut itself is pinned through its first caller (row_facts_spec.rb).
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
