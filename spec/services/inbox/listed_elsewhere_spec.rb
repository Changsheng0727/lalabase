# frozen_string_literal: true

require 'rails_helper'

# What:  Inbox::ListedElsewhere, the one owner of "which inbox rows are shown in a
#        place of their own instead of the lists of the notifications": a row about
#        a conversation, in an organisation where conversations are switched on.
# Why:   the two lists, their counts, the bulk actions and the banner all leave such
#        a row out. Asked in one place they cannot disagree about which rows those
#        are, and a row of an organisation that is switched off stays where it was.
# How:   one reader with a row about a ticket and a row about a conversation in an
#        organisation that is on and in one that is off (the organisation's own
#        switch, the variable of the instance unset).
RSpec.describe Inbox::ListedElsewhere, :ci_guard do
  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Süd GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }

  before { switch_conversations(on: false) }

  after { ActsAsTenant.current_tenant = nil }

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  # One unread row about a ticket and one about a conversation, as [ticket row, conversation row].
  def mix_in(org)
    Prosopite.pause do
      project = in_org(org) do
        create(:membership, user: reader, organisation: org, role: create(:admin_role, organisation: org), active: true)
        create(:project, organisation: org)
      end
      [unread_ticket_rows(recipient: reader, project: project, count: 1).first,
       unread_conversation_rows(organisation: org, recipient: reader, author: author).first.first]
    end
  end

  def rows_of(org)
    Notification.where(recipient_id: reader.id, organisation_id: org.id)
  end

  it 'names the type of a row about a conversation, and nothing else' do
    expect(described_class::TYPES).to eq([Notification::CONVERSATION_TYPE])
    expect(described_class::TYPES).to be_frozen
  end

  describe '.organisation_ids' do
    it 'answers the organisations that are on among those given, and reads nothing for it' do
      organisations = [on, off]

      statements = capture_sql { expect(described_class.organisation_ids(organisations: organisations)).to eq([on.id]) }

      expect(statements).to be_empty
    end

    it 'answers nothing where every organisation is off, and for no organisation' do
      expect(described_class.organisation_ids(organisations: [off])).to eq([])
      expect(described_class.organisation_ids(organisations: [])).to eq([])
    end

    it 'answers every organisation once the instance switches conversations on, still without a statement' do
      organisations = [on, off]
      switch_conversations(on: true)

      statements = capture_sql do
        expect(described_class.organisation_ids(organisations: organisations)).to eq([on.id, off.id])
      end

      expect(statements).to be_empty
    end
  end

  describe '.in?' do
    it 'follows the switch of the organisation' do
      expect(described_class.in?(on)).to be(true)
      expect(described_class.in?(off)).to be(false)
      expect(described_class.in?(nil)).to be(false)
    end
  end

  describe '.without' do
    it 'leaves the row about a conversation out where the organisation is among the ids, and keeps the ticket' do
      ticket_row, conversation_row = mix_in(on)

      kept = in_org(on) { described_class.without(rows_of(on), organisation_ids: [on.id]).pluck(:id) }

      expect(kept).to eq([ticket_row.id])
      expect(in_org(on) { rows_of(on).pluck(:id) }).to contain_exactly(ticket_row.id, conversation_row.id)
    end

    it 'keeps the row about a conversation of an organisation that is not among the ids' do
      ticket_row, conversation_row = mix_in(off)

      kept = in_org(off) { described_class.without(rows_of(off), organisation_ids: [on.id]).pluck(:id) }

      expect(kept).to contain_exactly(ticket_row.id, conversation_row.id)
    end

    it 'decides row by row above the organisations' do
      on_ticket, on_conversation = mix_in(on)
      off_ticket, off_conversation = mix_in(off)

      kept = ActsAsTenant.without_tenant do
        described_class.without(Notification.where(recipient_id: reader.id), organisation_ids: [on.id]).pluck(:id)
      end

      expect(kept).to contain_exactly(on_ticket.id, off_ticket.id, off_conversation.id)
      expect(kept).not_to include(on_conversation.id)
    end

    it 'hands the relation back untouched when no organisation is named' do
      ActsAsTenant.without_tenant do
        relation = Notification.where(recipient_id: reader.id)

        expect(described_class.without(relation, organisation_ids: [])).to equal(relation)
      end
    end

    # The column allows no NULL today. The condition is written for one all the
    # same: a row without a type is no row about a conversation, and a plain
    # NOT (type = ... AND organisation = ...) would drop it.
    it 'keeps a row without a type' do
      one_row = Notification.sanitize_sql_array(
        ['(SELECT CAST(NULL AS varchar) AS notifiable_type, CAST(? AS uuid) AS organisation_id) notifications', on.id]
      )

      kept, naive = ActsAsTenant.without_tenant do
        typeless = Notification.from(one_row)
        [described_class.without(typeless, organisation_ids: [on.id]).count,
         typeless.where.not(notifiable_type: Notification::CONVERSATION_TYPE, organisation_id: on.id).count]
      end

      expect(kept).to eq(1)
      expect(naive).to eq(0)
    end

    it 'compares the type in a way that never answers NULL' do
      sql = ActsAsTenant.without_tenant { described_class.without(Notification.all, organisation_ids: [on.id]).to_sql }

      expect(sql).to include('IS NOT DISTINCT FROM')
    end
  end

  describe '.row?' do
    it 'is true for the row about a conversation where the organisation is on, and for no other row' do
      on_ticket, on_conversation = mix_in(on)
      off_ticket, off_conversation = mix_in(off)

      answers = [on_ticket, on_conversation, off_ticket, off_conversation].map do |row|
        in_org(row.organisation) { described_class.row?(row) }
      end

      expect(answers).to eq([false, true, false, false])
    end

    it 'does not load the organisation of the row while the instance switch is on' do
      _ticket, conversation_row = mix_in(off)
      switch_conversations(on: true)
      row = in_org(off) { Notification.find(conversation_row.id) }

      statements = capture_sql { expect(described_class.row?(row)).to be(true) }

      expect(statements).to be_empty
    end
  end

  # The number at "Mitteilungen" and the rows a list shows are two answers to one
  # question. They are asked of two owners; this holds them together.
  describe 'the notifications number of Notifications::UnreadSplit' do
    it 'counts the unread rows this owner leaves in the list, where on and where off' do
      [on, off].each do |org|
        mix_in(org)
        Current.reset

        split, listed = Prosopite.pause do
          in_org(org) do
            ids = described_class.organisation_ids(organisations: [org])
            [Notifications::UnreadSplit.call(user: reader, organisation: org),
             described_class.without(Notification.inbox_unread(reader, org), organisation_ids: ids).count]
          end
        end

        expect(split.notifications).to eq(listed)
        expect(split.total).to eq(2)
      end
    end

    it 'is asked of this owner, not of the switch a second time' do
      expect(described_class).to receive(:in?).with(on).and_call_original

      in_org(on) { Notifications::UnreadSplit.call(user: reader, organisation: on) }
    end
  end
end
