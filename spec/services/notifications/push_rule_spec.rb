# frozen_string_literal: true

require 'rails_helper'

# What: Notifications::PushRule, which inbox rows push to the clients of their
#   reader: one example per kind, pushing and not pushing.
# Why: a push interrupts a person. Only a comment, a message, an assignment to
#   the reader and a mention push; every other row stays in the inbox. What is
#   quiet is asked of Notifications::RowLine, so a quiet action added there stops
#   pushing without a change here (the example that changes the constant).
# How: rows with the payload the fanout writes (activity_id, action, parameters),
#   built and not saved; an assignment names its person through a saved activity,
#   as the fanout's rows do. No producer of a mention row exists in the code
#   today, so the mention is a row built by hand.
RSpec.describe Notifications::PushRule, type: :service do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:ticket) { create(:ticket, project: project, organisation: organisation) }
  let(:actor) { create(:user) }
  let(:reader) { create(:user) }
  let(:somebody_else) { create(:user) }

  before { ActsAsTenant.current_tenant = organisation }

  after do
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  def row(action = nil, notifiable: ticket, event_type: 'system_message', activity_id: SecureRandom.uuid,
          row_actor: actor, row_organisation: organisation)
    payload = { 'activity_id' => activity_id, 'parameters' => {} }
    payload['action'] = action if action
    build(:notification, recipient: reader, organisation: row_organisation, project: project, notifiable: notifiable,
                         actor: row_actor, event_type: event_type, channel: 'in_app', payload: payload)
  end

  def assignment(action, person, activity_organisation: organisation)
    activity = ActsAsTenant.with_tenant(activity_organisation) do
      create(:activity, organisation: activity_organisation, trackable: ticket, actor: actor, action: action,
                        key: "ticket.#{action}", secondary: person, parameters: {})
    end
    row(action, event_type: action == 'assigned' ? 'ticket_assigned' : 'ticket_unassigned', activity_id: activity.id)
  end

  def push?(notification)
    described_class.push?(row: notification, reader: reader)
  end

  def kind(notification)
    described_class.new(row: notification, reader: reader).kind
  end

  describe 'the kinds that push' do
    it 'pushes a comment on a ticket' do
      expect(kind(row('post_added', event_type: 'ticket_commented'))).to eq(:comment)
    end

    it 'pushes a message in a conversation' do
      conversation = create(:conversation, organisation: organisation, creator: actor)
      message = row(nil, notifiable: conversation, event_type: 'conversation_posted')

      expect(kind(message)).to eq(:message)
    end

    it 'pushes an assignment to the reader, and not the same assignment to somebody else' do
      expect(kind(assignment('assigned', reader))).to eq(:assignment)
      expect(push?(assignment('assigned', somebody_else))).to be(false)
    end

    # AN8: nothing in the core writes a mention row today; the rule covers the kind for the
    # day something does.
    it 'pushes a mention, a row built by hand' do
      expect(kind(row('mentioned', event_type: 'mention'))).to eq(:mention)
    end
  end

  describe 'the kinds that do not push' do
    it 'does not push a withdrawn assignment, not even of the reader; an assignment of the reader does' do
      expect(push?(assignment('unassigned', reader))).to be(false)
      expect(push?(assignment('assigned', reader))).to be(true)
    end

    %w[status_changed priority_changed moved created].each do |action|
      it "does not push #{action}; a comment on the same ticket does" do
        expect(push?(row(action, event_type: 'ticket_status_changed'))).to be(false)
        expect(push?(row('post_added', event_type: 'ticket_commented'))).to be(true)
      end
    end

    Notifications::RowLine::QUIET_ACTIONS.each do |action|
      it "does not push the quiet #{action}; a comment does" do
        expect(push?(row(action))).to be(false)
        expect(push?(row('post_added', event_type: 'ticket_commented'))).to be(true)
      end
    end

    it 'does not push an event of a project, while a comment on a ticket of it does' do
      %w[project_announcement tickets_bulk_changed tickets_bulk_moved tickets_bulk_deleted document_added].each do |type|
        expect(push?(row('updated', notifiable: project, event_type: type))).to be(false)
      end
      expect(push?(row('post_added', event_type: 'ticket_commented'))).to be(true)
    end

    it 'does not push the code index, while a comment does' do
      repository = build(:project_repository, project: project, organisation: organisation)
      %w[index_completed index_failed].each do |type|
        expect(push?(row(nil, notifiable: repository, event_type: type))).to be(false)
      end
      expect(push?(row('post_added', event_type: 'ticket_commented'))).to be(true)
    end

    it 'does not push a kind it does not know, while a comment does' do
      expect(push?(row('deleted'))).to be(false)
      expect(push?(row('renamed', event_type: 'ticket_commented'))).to be(false)
      expect(push?(row(nil, notifiable: project, event_type: 'system_message'))).to be(false)
      expect(push?(row('post_added', event_type: 'ticket_commented'))).to be(true)
    end

    # AN9: the fanout writes no row for whoever acted; a row that names the reader as its
    # actor pushes nothing all the same.
    it "does not push the reader's own action; the same row by somebody else does" do
      expect(push?(row('post_added', event_type: 'ticket_commented', row_actor: reader))).to be(false)
      expect(push?(row('post_added', event_type: 'ticket_commented', row_actor: somebody_else))).to be(true)
    end

    it "names the reader only through an activity of the row's own organisation" do
      other = create(:organisation)

      expect(push?(assignment('assigned', reader, activity_organisation: other))).to be(false)
      expect(push?(assignment('assigned', reader))).to be(true)
    end
  end

  # The rule asks RowLine, it does not keep a list of its own: a quiet action added to the
  # constant stops pushing at once.
  describe 'following Notifications::RowLine' do
    it 'stops pushing a comment once RowLine counts it quiet, and pushes it while it does not' do
      comment = row('post_added', event_type: 'ticket_commented')
      expect(push?(comment)).to be(true)

      stub_const('Notifications::RowLine::QUIET_ACTIONS', Notifications::RowLine::QUIET_ACTIONS + ['post_added'])

      expect(Notifications::RowLine.new(comment, viewer: reader).quiet?).to be(true)
      expect(push?(comment)).to be(false)
    end

    it 'stops pushing an assignment once RowLine names no person for it, and pushes it while it does' do
      to_reader = assignment('assigned', reader)
      expect(push?(to_reader)).to be(true)

      stub_const('Notifications::RowLine::ASSIGNMENTS', ['unassigned'])

      expect(Notifications::RowLine.assignment_activity_ids([to_reader])).to be_empty
      expect(push?(to_reader)).to be(false)
    end
  end
end
