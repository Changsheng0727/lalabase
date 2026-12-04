# frozen_string_literal: true

require 'rails_helper'

# What:  the two unread numbers of an organisation's navigation for one person:
#        notifications (what happens in the system) and messages (the
#        conversations with something unread for them), and the one place that
#        says which rule counts where (Notifications::UnreadSplit).
# Why:   a row about a conversation counted among the notifications, and the
#        row of the messages had no number. The split holds only where
#        conversations are switched on: switched off, an organisation has one
#        place, and everything counts there as before.
# How:   the same reader with the same mix of rows in an organisation that is
#        on and in one that is off, side by side (the organisation's own
#        switch, the variable of the instance unset).
RSpec.describe Notifications::UnreadSplit, :ci_guard do
  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Süd GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }

  after { ActsAsTenant.current_tenant = nil }

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  def member(org, user, role: nil)
    in_org(org) do
      create(:membership, user: user, organisation: org, role: role || create(:role, organisation: org), active: true)
    end
    user
  end

  # A project of `org` whose tickets `user` may read.
  def readable_project(org, user)
    in_org(org) do
      create(:project, organisation: org).tap do |project|
        create(:project_permission, user: user, project: project, tickets_access: 'read_write')
      end
    end
  end

  # Two unread rows about tickets and two unread conversations, one of them
  # with three posts folded into its one row.
  def mix_in(org, user = reader)
    member(org, user) unless Membership.exists?(user_id: user.id, organisation_id: org.id)
    Prosopite.pause do
      unread_ticket_rows(recipient: user, project: readable_project(org, user), count: 2)
      unread_conversation_rows(organisation: org, recipient: user, author: author, posts: [1, 3])
    end
  end

  # Asked as a page asks: under the tenant of the organisation, in a request of
  # its own (the project access behind the rule is kept per request).
  def split(org, user = reader)
    Current.reset
    in_org(org) { described_class.call(user: user, organisation: org) }
  end

  def inbox_unread(org, user = reader)
    Current.reset
    in_org(org) { Notification.inbox_unread(user, org).count }
  end

  describe 'where conversations are switched on' do
    before { mix_in(on) }

    it 'counts the rows about tickets as notifications and one message per conversation with something unread' do
      expect(split(on)).to have_attributes(notifications: 2, messages: 2, total: 4)
      expect(inbox_unread(on)).to eq(4)
    end

    it 'counts a conversation once, however many posts its row holds' do
      folded = in_org(on) { Notification.messages_unread(reader, on).pluck(:group_count) }

      expect(folded).to contain_exactly(1, 3)
      expect(split(on).messages).to eq(2)
    end

    it 'hands out plain integers' do
      counts = split(on)

      expect([counts.notifications, counts.messages, counts.total]).to eq([2, 2, 4]).and all(be_an(Integer))
    end

    it 'counts no message once its row is read, and no notification once its row is archived' do
      in_org(on) do
        Notification.messages_unread(reader, on).first.update_columns(state: 'read', read_at: Time.current)
        Notification.notifications_unread(reader, on).first.update_columns(state: 'archived', archived_at: Time.current)
      end

      expect(split(on)).to have_attributes(notifications: 1, messages: 1, total: 2)
    end
  end

  describe 'where conversations are switched off' do
    before { mix_in(off) }

    it 'counts everything as a notification, as before, and no message' do
      expect(split(off)).to have_attributes(notifications: 4, messages: 0, total: 4)
      expect(inbox_unread(off)).to eq(4)
    end

    it 'splits once the instance switches conversations on for every organisation' do
      switch_conversations(on: true)

      expect(split(off)).to have_attributes(notifications: 2, messages: 2, total: 4)
    end
  end

  it 'answers each organisation by its own switch for the same reader' do
    mix_in(on)
    mix_in(off)

    expect(split(on)).to have_attributes(notifications: 2, messages: 2)
    expect(split(off)).to have_attributes(notifications: 4, messages: 0)
  end

  # The two halves are rules of the data: they ask no switch. Only the service
  # decides which of them counts where.
  describe 'the two scopes beside Notification.inbox_unread' do
    it 'cut the inbox rule in two by the subject of a row, in either organisation' do
      [on, off].each do |org|
        mix_in(org)
        Current.reset
        # The same reads for two organisations, one after the other.
        all, notifications, messages = Prosopite.pause do
          in_org(org) do
            [Notification.inbox_unread(reader, org).pluck(:id),
             Notification.notifications_unread(reader, org).pluck(:id, :notifiable_type),
             Notification.messages_unread(reader, org).pluck(:id, :notifiable_type)]
          end
        end

        expect(notifications.map(&:last)).to eq(%w[Ticket Ticket])
        expect(messages.map(&:last)).to eq(%w[Conversation Conversation])
        expect(notifications.map(&:first) + messages.map(&:first)).to match_array(all)
      end
    end
  end

  # Who gets a row about a conversation is the read rule of the conversation
  # (Notification.readable). The split counts by it and adds no rule of its own.
  describe 'somebody who no longer reads a conversation' do
    let(:conversations) { in_org(on) { Conversation.where(organisation_id: on.id).to_a } }

    before { mix_in(on) }

    it 'counts no row of a conversation they left, as a message or as a notification' do
      expect(split(on)).to have_attributes(notifications: 2, messages: 2, total: 4)

      in_org(on) { ConversationParticipant.where(conversation: conversations.first, user_id: reader.id).delete_all }

      expect(split(on)).to have_attributes(notifications: 2, messages: 1, total: 3)
      expect(inbox_unread(on)).to eq(3)
    end

    it 'counts no message for a deactivated member' do
      expect(split(on)).to have_attributes(notifications: 2, messages: 2, total: 4)

      Membership.where(user_id: reader.id, organisation_id: on.id).update_all(active: false)

      # The rows about tickets are measured by the project, as the inbox rule measures them.
      expect(split(on)).to have_attributes(messages: 0)
      expect(split(on).total).to eq(inbox_unread(on))
    end

    it 'counts no row for an account admin who does not take part' do
      admin = member(on, create(:user), role: in_org(on) { create(:role, title: 'account_admin', organisation: on) })
      in_org(on) do
        conversations.each do |conversation|
          create(:notification, recipient: admin, organisation: on, project: nil, notifiable: conversation,
                                event_type: 'conversation_posted', channel: 'in_app', state: 'queued')
        end
        create(:notification, recipient: admin, organisation: on, project: nil, notifiable: on,
                              channel: 'in_app', state: 'queued')
      end

      expect(split(on, admin)).to have_attributes(notifications: 1, messages: 0, total: 1)
      expect(inbox_unread(on, admin)).to eq(1)
    end
  end

  # App code reads the two numbers under these names: `something.notifications`
  # is an association there, and the guard of the inbox rule takes it for a
  # read of rows. The locals are those of the one streams partial.
  describe 'the value' do
    it 'says each number under a second name, and hands the locals of the count streams' do
      mix_in(on)
      counts = split(on)

      expect(counts).to have_attributes(notifications_count: 2, messages_count: 2)
      expect(counts.stream_locals).to eq(unread_count: 2, messages_count: 2)
      expect(described_class::Counts.new(notifications: 7, messages: 3))
        .to have_attributes(notifications_count: 7, messages_count: 3, total: 10, stream_locals: { unread_count: 7, messages_count: 3 })
    end
  end

  describe 'without a person or an organisation' do
    it 'answers zeros' do
      mix_in(on)

      expect(split(on)).to have_attributes(notifications: 2, messages: 2, total: 4)
      expect(described_class.call(user: nil, organisation: on)).to have_attributes(notifications: 0, messages: 0, total: 0)
      expect(described_class.call(user: reader, organisation: nil)).to have_attributes(notifications: 0, messages: 0, total: 0)
    end
  end
end
