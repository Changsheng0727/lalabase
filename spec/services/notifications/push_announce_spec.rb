# frozen_string_literal: true

require 'rails_helper'

# What: Notifications::PushAnnounce, the seam between a written inbox row and the
#   push to its reader's clients: one Notifications::PushDeliveryJob per row and
#   push subscription, enqueued after the commit that wrote the row, from both
#   places that write rows (the fanout, a message into a conversation).
# Why: the fanout runs in the transaction of its outbox event, and a failed run
#   rolls every row back (OutboxEvent#process!). A job is enqueued on a
#   connection of its own (Solid Queue), so one enqueued inside the transaction
#   would stay after the rollback and push a row that does not exist (AN1: it
#   does stay; see 'a run that fails after the enqueue'). And a push is a hint:
#   no failure of it may cost a notification or turn a written message into "not
#   sent". A second message into a still unread conversation folds into the row
#   the web was already told of; the push hears of it all the same.
# How: through the real OutboxEvent#process! and Actors::PostToConversation, on
#   the queue the test environment runs (Solid Queue), so a job is a row that a
#   rollback takes along or not, as in production. Every refusal stands next to
#   the job the same setup enqueues otherwise.
RSpec.describe Notifications::PushAnnounce, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }

  # The jobs are read from Solid Queue, the adapter of the test environment.
  # Pinned here: a spec that switches the adapter to :test and does not put it
  # back would leave this file reading an empty queue.
  around do |example|
    previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :solid_queue
    example.run
  ensure
    ActiveJob::Base.queue_adapter = previous_adapter
  end

  after do
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  # The push jobs in the queue: [notification id, subscription id] each.
  def push_jobs
    SolidQueue::Job.where(class_name: 'Notifications::PushDeliveryJob').map do |job|
      job.arguments['arguments'].first.values_at('notification_id', 'push_subscription_id')
    end
  end

  def subscribe(user)
    token = create(:personal_access_token, :app_session, user: user)
    create(:push_subscription, personal_access_token: token, user: user)
  end

  describe 'through the fanout of an outbox event' do
    before { ActsAsTenant.current_tenant = organisation }

    let(:project) { create(:project, organisation: organisation) }
    let(:admin_role) { create(:admin_role, organisation: organisation) }
    let!(:actor) { account_admin }
    let(:ticket) { create(:ticket, project: project, creator: actor) }
    let!(:reader) { account_admin }
    let!(:quiet_reader) { account_admin }
    let!(:subscription) { subscribe(reader) }
    let(:event_time) { Time.current }

    # The actor follows the ticket as its creator already.
    before do
      Prosopite.pause do
        [reader, quiet_reader].each do |user|
          NotificationSubscription.create!(user: user, subscribable: ticket, mode: 'follow')
        end
      end
    end

    def account_admin
      create(:user).tap do |user|
        create(:membership, user: user, organisation: organisation, role: admin_role, active: true)
      end
    end

    def comment_event
      post = create(:post, ticket: ticket, user: actor, organisation: organisation)
      activity = create(:activity, organisation: organisation, trackable: ticket, actor: actor, action: 'post_added',
                                   key: 'ticket.post_added', secondary: post, parameters: {}, created_at: event_time)
      OutboxEvent.find_by!(activity: activity)
    end

    def run(event)
      Prosopite.pause { event.reload.process! }
    end

    def row_of(user)
      Notification.find_by!(recipient: user, notifiable: ticket, channel: 'in_app')
    end

    it "enqueues one job for the reader's subscription, none for the actor and none for a reader without one" do
      subscribe(actor)

      run(comment_event)

      expect(push_jobs).to eq([[row_of(reader).id, subscription.id]])
      expect(Notification.where(recipient: actor, notifiable: ticket)).not_to exist
      expect(row_of(quiet_reader)).to be_present
    end

    it 'enqueues one job per subscription of the reader: two signed-in clients, two jobs' do
      second = subscribe(reader)

      run(comment_event)
      row = row_of(reader)

      expect(push_jobs).to contain_exactly([row.id, subscription.id], [row.id, second.id])
    end

    # Check 16, second half: the second comment folds into the unread row of the first.
    it 'enqueues a job again for an event that folds into the unread row' do
      run(comment_event)
      row = row_of(reader)

      run(comment_event)

      expect(row.reload.group_count).to eq(2)
      expect(push_jobs).to eq([[row.id, subscription.id], [row.id, subscription.id]])
    end

    # Check 17 and AN1: the run fails after the push was handed its rows.
    describe 'a run that fails after the enqueue' do
      it 'leaves no job when the run fails at its last step; the same run without the failure leaves one' do
        event = comment_event
        allow(event).to receive(:mark_processed!).and_raise('connection lost')

        expect { Prosopite.pause { event.process! } }.to raise_error('connection lost')

        expect(Notification.where(notifiable: ticket)).not_to exist
        expect(push_jobs).to be_empty

        allow(event).to receive(:mark_processed!).and_call_original
        run(event)

        expect(push_jobs).to eq([[row_of(reader).id, subscription.id]])
      end

      it 'leaves no job when the fanout fails after its rows were announced; its retry leaves one' do
        event = comment_event
        allow_any_instance_of(Notifications::FanoutService).to receive(:batch_schedule_delivery).and_raise('queue away')

        run(event)

        expect(event.reload).to have_attributes(processed_at: nil, retry_count: 1)
        expect(Notification.where(notifiable: ticket)).not_to exist
        expect(push_jobs).to be_empty

        allow_any_instance_of(Notifications::FanoutService).to receive(:batch_schedule_delivery).and_call_original
        run(event)

        expect(event.reload.processed_at).to be_present
        expect(push_jobs).to eq([[row_of(reader).id, subscription.id]])
      end

      it 'leaves no job either when the caller holds a transaction that rolls back' do
        event = comment_event

        ActiveRecord::Base.transaction do
          run(event)
          raise ActiveRecord::Rollback
        end

        expect(push_jobs).to be_empty
        expect(OutboxEvent.find(event.id).processed_at).to be_nil
      end
    end

    # Check 17: a push is a hint. Whatever goes wrong in it, the notifications stay.
    describe 'an error inside the push' do
      before { allow(Rails.error).to receive(:report) }

      it 'keeps every notification when the query fails, reports it and raises nothing' do
        allow(PushSubscription).to receive(:where).and_raise(ActiveRecord::ConnectionNotEstablished, 'database away')
        event = comment_event

        expect { run(event) }.not_to raise_error

        expect(event.reload.processed_at).to be_present
        expect(Notification.where(notifiable: ticket, channel: 'in_app').pluck(:recipient_id))
          .to contain_exactly(reader.id, quiet_reader.id)
        expect(push_jobs).to be_empty
        expect(Rails.error).to have_received(:report).with(
          an_instance_of(ActiveRecord::ConnectionNotEstablished),
          hash_including(handled: true, source: 'notifications.push_announce')
        ).once
      end

      it 'keeps every notification when the enqueue fails, also for a bug, and raises nothing' do
        allow(ActiveJob).to receive(:perform_all_later).and_raise(NoMethodError, "undefined method 'id' for nil")
        event = comment_event

        expect { run(event) }.not_to raise_error

        expect(event.reload.processed_at).to be_present
        expect(Notification.where(notifiable: ticket, channel: 'in_app').count).to eq(2)
        expect(Rails.error).to have_received(:report).with(
          an_instance_of(NoMethodError), hash_including(handled: true, source: 'notifications.push_announce')
        ).once
      end

      it 'keeps every notification when even the hand-over inside the transaction fails' do
        allow(ActiveRecord).to receive(:after_all_transactions_commit).and_raise(ArgumentError, 'no block')
        event = comment_event

        expect { run(event) }.not_to raise_error

        expect(event.reload.processed_at).to be_present
        expect(Notification.where(notifiable: ticket, channel: 'in_app').count).to eq(2)
        expect(Rails.error).to have_received(:report).once
      end

      it 'reports nothing and enqueues the job when nothing fails' do
        run(comment_event)

        expect(push_jobs).to eq([[row_of(reader).id, subscription.id]])
        expect(Rails.error).not_to have_received(:report)
      end
    end
  end

  # Check 16, first half: a conversation tells the web of new rows only, the push of
  # every message.
  describe 'through a message into a conversation' do
    before { ActsAsTenant.current_tenant = organisation }

    let(:author) { member }
    let(:reader) { member }
    let(:conversation) { create(:conversation, creator: author, title: 'Angebot Beispiel') }
    let!(:subscription) { subscribe(reader) }
    let(:start) { Time.zone.local(2026, 11, 24, 9, 0, 0) }

    before do
      travel_to(start)
      [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    end

    after { travel_back }

    def member
      user = create(:user)
      create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation),
                          active: true)
      User.find(user.id)
    end

    def write(at:)
      travel_to(at)
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                      params: { body: 'Hier ist der Stand.' }, current_user: author)
    end

    def reader_row
      Notification.find_by!(recipient: reader, notifiable: conversation)
    end

    it 'enqueues a job for the first message and again for a second one into the still unread row' do
      announced = []
      allow(Notifications::AnnounceRows).to receive(:call).and_wrap_original do |original, rows:, organisation:|
        announced << rows.map(&:id)
        original.call(rows: rows, organisation: organisation)
      end

      expect(write(at: start + 1.minute)).to be_success
      row = reader_row
      expect(push_jobs).to eq([[row.id, subscription.id]])

      expect(Prosopite.pause { write(at: start + 2.minutes) }).to be_success

      expect(row.reload).to have_attributes(group_count: 2, state: 'queued')
      expect(push_jobs).to eq([[row.id, subscription.id], [row.id, subscription.id]])
      # The web heard of the row once: the fold is not announced again.
      expect(announced).to eq([[row.id], []])
    end

    it 'names the folded row in the outcome of the notifier and not among the rows for the web' do
      write(at: start + 1.minute)
      travel_to(start + 2.minutes)
      post = create(:conversation_post, conversation: conversation, user: author, body: 'Noch etwas.')

      outcome = Notifications::ConversationNotifier.call(post: post)

      expect(outcome.rows).to be_empty
      expect(outcome.folded.map(&:id)).to eq([reader_row.id])
    end

    it 'enqueues nothing for the author of the message (AN9), who has a subscription too' do
      own = subscribe(author)

      write(at: start + 1.minute)

      expect(push_jobs.map(&:last)).to eq([subscription.id])
      expect(push_jobs.map(&:last)).not_to include(own.id)
    end
  end

  describe 'the rows it is handed' do
    before { ActsAsTenant.current_tenant = organisation }

    let(:recipient) { create(:user) }
    let!(:subscription) { subscribe(recipient) }

    def row(channel: 'in_app')
      create(:notification, recipient: recipient, organisation: organisation, channel: channel)
    end

    it 'leaves out a row of the mail channel and takes the row of the app' do
      mail = row(channel: 'email')
      app = row

      described_class.call(rows: [mail, app])

      expect(push_jobs).to eq([[app.id, subscription.id]])
    end

    it 'enqueues at once without a transaction, after the commit inside one, and nothing after a rollback' do
      first = row
      described_class.call(rows: [first])
      expect(push_jobs).to eq([[first.id, subscription.id]])

      second = row
      ActiveRecord::Base.transaction do
        described_class.call(rows: [second])
        expect(push_jobs.size).to eq(1)
      end
      # Compared as a set: the jobs carry random ids and one created_at, so the
      # queue keeps no order between them.
      expect(push_jobs).to contain_exactly([first.id, subscription.id], [second.id, subscription.id])

      third = row
      ActiveRecord::Base.transaction do
        described_class.call(rows: [third])
        raise ActiveRecord::Rollback
      end
      expect(push_jobs.size).to eq(2)
    end

    it 'enqueues nothing for a reader without a subscription, and for no rows' do
      other = create(:notification, recipient: create(:user), organisation: organisation, channel: 'in_app')

      described_class.call(rows: [other])
      described_class.call(rows: [])

      expect(push_jobs).to be_empty
      described_class.call(rows: [row])
      expect(push_jobs.size).to eq(1)
    end
  end
end
