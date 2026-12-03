# frozen_string_literal: true

require 'rails_helper'

# What:  User#unread_notifications_count answers for ONE organisation, by the one
#        rule of the inbox (Notification.inbox_unread), and takes no other call.
# Why:   called without an organisation it counted the person's unread in-app
#        rows with no read rule at all: under a tenant every row of that
#        organisation, the row of a conversation they had left and the rows of a
#        project they had lost included; with tenant scoping taken off, the rows
#        of every organisation. No caller asked it that way, so the argument is
#        required and the unruled count is gone. A count above the organisations
#        reads Notifications::UnreadSignals.counts_for.
# How:   one person with one unread row they may read in the organisation, and
#        beside it, one at a time, each row the rule leaves out: a read one, an
#        archived one, one of the mail channel, one about a conversation they
#        no longer take part in, one of a project they may not read, one of
#        another member, one in another organisation. What counts beside it: a
#        row in each unread state, a row of a project they may read, a row of
#        a conversation they take part in. One example puts every kind into
#        one inbox, and one holds that nothing else about a row decides: a
#        folded row is one row, and a row counts whoever caused it, however
#        old or unimportant it is and whatever it is about.
RSpec.describe User, '#unread_notifications_count', :ci_guard do
  let(:user) { create(:user) }
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }

  after { ActsAsTenant.current_tenant = nil }

  before do
    [organisation, other_organisation].each do |org|
      ActsAsTenant.with_tenant(org) do
        create(:membership, user: user, organisation: org, role: create(:role, title: 'Member', organisation: org),
                            active: true)
      end
    end
  end

  def unread_row(org, **attributes)
    ActsAsTenant.with_tenant(org) do
      create(:notification, recipient: user, organisation: org, project: nil, channel: 'in_app', state: 'queued',
                            **attributes)
    end
  end

  # A conversation of the organisation the person takes part in, and its unread
  # row. The block gets the participation before the row is written.
  def unread_row_of_a_conversation(org)
    ActsAsTenant.with_tenant(org) do
      author = create(:user)
      create(:membership, user: author, organisation: org, active: true)
      conversation = create(:conversation, organisation: org, creator: author)
      participation = create(:conversation_participant, conversation: conversation, organisation: org, user: user)
      yield participation if block_given?
      unread_row(org, notifiable: conversation, event_type: 'conversation_posted')
    end
  end

  # The conversation exists and the person once took part: the participant row is
  # gone, which is how a participation ends.
  def unread_row_of_a_left_conversation(org)
    unread_row_of_a_conversation(org, &:destroy!)
  end

  # Another active member of the organisation and an unread row of theirs that
  # they may read.
  def unread_row_of_another_member(org)
    ActsAsTenant.with_tenant(org) do
      other = create(:user)
      create(:membership, user: other, organisation: org, role: Role.find_by!(organisation: org, title: 'Member'),
                          active: true)
      [other, create(:notification, recipient: other, organisation: org, project: nil, channel: 'in_app',
                                    state: 'queued')]
    end
  end

  # A row about a ticket of a project: the person may read tickets there, or
  # holds no right in that project (one they lost, or never had).
  def unread_row_of_a_project(org, readable:)
    ActsAsTenant.with_tenant(org) do
      project = create(:project, organisation: org)
      create(:project_permission, user: user, project: project, tickets_access: 'read_only') if readable
      ticket = create(:ticket, project: project, organisation: org, creator: create(:user))
      unread_row(org, project: project, notifiable: ticket)
    end
  end

  def count_in(org)
    ActsAsTenant.with_tenant(org) { user.unread_notifications_count(org) }
  end

  # The same question with tenant scoping taken off: the organisation that is
  # named decides, not the block the caller runs in.
  def count_without_tenant(org)
    ActsAsTenant.without_tenant { user.unread_notifications_count(org) }
  end

  def rule_in(org)
    ActsAsTenant.with_tenant(org) { Notification.inbox_unread(user, org).count }
  end

  # Every unread in-app row of the person, whatever organisation and whatever rule.
  def unruled_rows
    ActsAsTenant.without_tenant { user.notifications.channel_in_app.unread.to_a }
  end

  it 'counts an unread row the person may read in the organisation, as the inbox rule does' do
    unread_row(organisation)

    expect(count_in(organisation)).to eq(1)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  # One row a line: the factory's rows written in a loop read to the N+1 watch
  # of the suite like one query repeated.
  it 'counts a row in every state that is unread: queued, sent and delivered' do
    queued = unread_row(organisation, state: 'queued')
    sent = unread_row(organisation, state: 'sent')
    delivered = unread_row(organisation, state: 'delivered')

    stored = ActsAsTenant.with_tenant(organisation) { Notification.where(id: [queued, sent, delivered]).pluck(:state) }
    expect(stored).to match_array(%w[queued sent delivered])
    expect(count_in(organisation)).to eq(3)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  it 'counts unread rows only: not a read one, not an archived one' do
    unread_row(organisation)
    read = unread_row(organisation, state: 'read', read_at: Time.current)
    archived = unread_row(organisation, state: 'archived', archived_at: Time.current)

    expect([read, archived]).to all(be_persisted)
    expect(count_in(organisation)).to eq(1)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  it 'counts rows of the in-app channel only: not the row of a mail' do
    unread_row(organisation)
    mail = unread_row(organisation, channel: 'email')

    expect(mail).to be_persisted
    expect(count_in(organisation)).to eq(1)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  it 'counts the row of a project the person may read, and not the row of a project they may not' do
    unread_row(organisation)
    readable = unread_row_of_a_project(organisation, readable: true)
    lost = unread_row_of_a_project(organisation, readable: false)

    expect(unruled_rows).to include(readable, lost)
    expect(count_in(organisation)).to eq(2)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  it 'counts the rows of this person only: not the unread row of another member' do
    unread_row(organisation)
    other, theirs = unread_row_of_another_member(organisation)

    expect(theirs.recipient).to eq(other)
    expect(ActsAsTenant.with_tenant(organisation) { other.unread_notifications_count(organisation) }).to eq(1)
    expect(count_in(organisation)).to eq(1)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  it 'counts the row of a conversation the person takes part in' do
    unread_row(organisation)
    theirs = unread_row_of_a_conversation(organisation)

    expect(theirs.notifiable_type).to eq('Conversation')
    expect(count_in(organisation)).to eq(2)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  it 'does not count the row of a conversation the person no longer takes part in' do
    unread_row(organisation)
    left = unread_row_of_a_left_conversation(organisation)

    expect(unruled_rows).to include(left)
    expect(count_in(organisation)).to eq(1)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  it 'does not count an unread row in another organisation' do
    unread_row(organisation)
    elsewhere = unread_row(other_organisation)

    expect(unruled_rows).to include(elsewhere)
    expect(count_in(organisation)).to eq(1)
    expect(count_in(organisation)).to eq(rule_in(organisation))
    expect(count_without_tenant(organisation)).to eq(1)
  end

  it 'counts exactly the rows of the rule when every kind stands in one inbox' do
    counted = [unread_row(organisation),
               unread_row(organisation, state: 'delivered'),
               unread_row_of_a_project(organisation, readable: true),
               unread_row_of_a_conversation(organisation)]
    unread_row(organisation, state: 'read', read_at: Time.current)
    unread_row(organisation, state: 'archived', archived_at: Time.current)
    unread_row(organisation, channel: 'email')
    unread_row_of_a_project(organisation, readable: false)
    unread_row_of_a_left_conversation(organisation)
    unread_row_of_another_member(organisation)
    unread_row(other_organisation)

    in_the_rule = ActsAsTenant.with_tenant(organisation) { Notification.inbox_unread(user, organisation).to_a }
    expect(in_the_rule).to match_array(counted)
    expect(count_in(organisation)).to eq(4)
    expect(count_without_tenant(organisation)).to eq(4)
  end

  # The rule has five terms and no other: recipient, organisation, channel,
  # state and what the person may read. The count is a number of rows.
  it 'counts a row whatever else it carries: folded events, no actor, its age, its priority, its subject' do
    folded = unread_row(organisation, group_count: 3)
    without_actor = unread_row(organisation, actor: nil)
    old = unread_row(organisation, created_at: 3.months.ago)
    unimportant = unread_row(organisation, priority: 'low')
    project = ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) }
    about_the_project = unread_row(organisation, notifiable: project)

    expect(folded.group_count).to eq(3)
    expect(without_actor.actor_id).to be_nil
    expect(old.created_at).to be < 2.months.ago
    expect(unimportant.priority).to eq('low')
    expect(about_the_project.notifiable_type).to eq('Project')
    expect(count_in(organisation)).to eq(5)
    expect(count_in(organisation)).to eq(rule_in(organisation))
  end

  # Asked the way a page of the organisation would ask (under its tenant), and
  # the way a reader above the organisations would (tenant scoping taken off):
  # there the call without an organisation counted two and three of these rows.
  it 'requires an organisation' do
    unread_row(organisation)
    unread_row_of_a_left_conversation(organisation)
    unread_row(other_organisation)
    expect(unruled_rows.size).to eq(3)

    ActsAsTenant.with_tenant(organisation) do
      expect { user.unread_notifications_count }.to raise_error(ArgumentError)
    end
    ActsAsTenant.without_tenant do
      expect { user.unread_notifications_count }.to raise_error(ArgumentError)
    end
    expect(user.method(:unread_notifications_count).arity).to eq(1)
  end

  # A caller hands over a variable. An empty one took the same unruled count.
  it 'counts nothing when the organisation it is handed is nil' do
    unread_row(organisation)
    unread_row_of_a_left_conversation(organisation)
    unread_row(other_organisation)

    expect(ActsAsTenant.with_tenant(organisation) { user.unread_notifications_count(nil) }).to eq(0)
    expect(ActsAsTenant.without_tenant { user.unread_notifications_count(nil) }).to eq(0)
    # With no tenant at all the model refuses the read, whatever it is handed.
    expect { user.unread_notifications_count(nil) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end
end
