# frozen_string_literal: true

require 'rails_helper'

# What:  what Notifications::InboxQuery hands the inbox above the organisations
#        about rows that are listed in a place of their own (a row about a
#        conversation, in an organisation where conversations are on): two
#        numbers per organisation, the organisations concerned, and a stamp that
#        such a row does not move.
# Why:   the level rows above the organisations and the switcher count
#        everything unread (`unread`), the pill of the list counts what the list
#        shows (`unread_listed`). Both come from one grouped query, so the page
#        reads no more than before. The stamp decides the banner "new
#        notifications" of that list, and the page that draws it and the job
#        that sends it have to get the same answer.
# How:   one reader with three unread rows about tickets and one unread row
#        about a conversation, in an organisation that is on and in one that is
#        off (the organisation's own switch, the variable of the instance unset).
RSpec.describe Notifications::InboxQuery, :ci_guard do
  # The statements of .reading for two organisations, as measured before the
  # counts were cut in two: the organisations of the reach and one grouped count
  # (what the person may open is kept from the read before).
  let(:reading_statements) { 2 }
  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Sued GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }
  let(:reach) { PersonalAccessToken::Reach.for_person(reader) }

  before do
    switch_conversations(on: false)
    Prosopite.pause
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  def mix_in(org, tickets: 3)
    project = in_org(org) do
      create(:membership, user: reader, organisation: org, role: create(:admin_role, organisation: org), active: true)
      create(:project, organisation: org)
    end
    { project: project,
      tickets: unread_ticket_rows(recipient: reader, project: project, count: tickets),
      conversation_row: unread_conversation_rows(organisation: org, recipient: reader, author: author).first.first }
  end

  def counts(**)
    answer = nil
    described_class.reading(user: reader, reach: reach, **) { |_rows, by_organisation| answer = by_organisation }
    answer
  end

  def stamp(for_reach = reach) = described_class.stamp(user: reader, reach: for_reach)

  describe '.reading' do
    it 'counts per organisation everything unread, and what the list of the notifications shows' do
      mix_in(on)
      mix_in(off)

      expect(counts).to eq([
                             { id: on.id, name: 'Nord GmbH', unread: 4, unread_listed: 3 },
                             { id: off.id, name: 'Sued GmbH', unread: 4, unread_listed: 4 }
                           ])
    end

    it 'counts zeros for an organisation without unread rows, and no read row' do
      mix = mix_in(on)
      mix_in(off, tickets: 0)
      in_org(on) { mix[:tickets].first.mark_as_read! }

      expect(counts).to eq([
                             { id: on.id, name: 'Nord GmbH', unread: 3, unread_listed: 2 },
                             { id: off.id, name: 'Sued GmbH', unread: 1, unread_listed: 1 }
                           ])
    end

    it 'keeps counting the whole reach when the rows are narrowed to one organisation' do
      mix_in(on)
      mix_in(off)

      expect(counts(organisation_id: on.id).map { |count| count.slice(:id, :unread, :unread_listed) })
        .to eq([{ id: on.id, unread: 4, unread_listed: 3 }, { id: off.id, unread: 4, unread_listed: 4 }])
    end

    it 'hands the caller the organisations whose rows are listed elsewhere, for the seam of the list' do
      on_mix = mix_in(on)
      off_mix = mix_in(off)
      listed = nil
      elsewhere = nil

      described_class.reading(user: reader, reach: reach) do |rows, _counts, listed_elsewhere|
        elsewhere = listed_elsewhere
        listed = Inbox::ListedElsewhere.without(rows, organisation_ids: listed_elsewhere).pluck(:id)
      end

      expect(elsewhere).to eq([on.id])
      expect(listed).to match_array((on_mix[:tickets] + off_mix[:tickets]).map(&:id) + [off_mix[:conversation_row].id])
    end

    it 'names every organisation once the instance switches conversations on' do
      mix_in(on)
      mix_in(off)
      switch_conversations(on: true)
      elsewhere = nil

      described_class.reading(user: reader, reach: reach) { |_rows, _counts, listed_elsewhere| elsewhere = listed_elsewhere }

      expect(elsewhere).to contain_exactly(on.id, off.id)
      expect(counts.map { |count| count[:unread_listed] }).to eq([3, 3])
    end

    it 'runs as many statements as before the counts were cut in two' do
      mix_in(on)
      mix_in(off)
      counts # warm-up: what the first read of a process caches

      statements = capture_sql { counts }

      puts "QUERIES reading: #{statements.size}"
      expect(statements.size).to eq(reading_statements)
      expect(statements.grep(/GROUP BY/i).size).to eq(1)
    end
  end

  describe '.stamp' do
    it 'is not moved by a message where conversations are on' do
      mix_in(on)
      mix_in(off)
      before_any = stamp

      unread_conversation_rows(organisation: on, recipient: reader, author: author)

      expect(stamp).to eq(before_any)
    end

    it 'is not moved when such a row is read' do
      mix = mix_in(on)
      mix_in(off)
      before_any = stamp

      in_org(on) { mix[:conversation_row].mark_as_read! }

      expect(stamp).to eq(before_any)
    end

    it 'is moved by a message where conversations are off' do
      mix_in(on)
      mix_in(off)
      before_any = stamp

      unread_conversation_rows(organisation: off, recipient: reader, author: author)

      expect(stamp).not_to eq(before_any)
    end

    it 'is moved by a notification where conversations are on' do
      mix = mix_in(on)
      mix_in(off)
      before_any = stamp

      unread_ticket_rows(recipient: reader, project: mix[:project], count: 1)

      expect(stamp).not_to eq(before_any)
    end

    # The page asks with the reach of the person, the job with a reach it
    # builds from the person's organisations. Which rows are listed elsewhere
    # is asked inside the query, so neither can leave it out.
    it 'is the stamp Notifications::UnreadSignals sends, after a message where on as well' do
      mix_in(on)
      mix_in(off)
      before_any = stamp
      signals = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to) { |stream, **opts| signals << [stream, opts] }
      unread_conversation_rows(organisation: on, recipient: reader, author: author)

      Notifications::UnreadSignals.call(user: reader)

      sent = signals.select { |stream, _opts| stream == Notifications::Streams.all_inboxes(reader) }
                    .map { |_stream, opts| opts[:locals][:stamp] }
      expect(sent).to eq([before_any])
    end
  end
end
