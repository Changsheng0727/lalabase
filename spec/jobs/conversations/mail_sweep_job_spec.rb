# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::MailSweepJob picks up what the mail about new messages lost after a
#   commit: a mail clock whose job could not be enqueued (or gave up), and an email row that
#   never reached EmailDeliveryJob.
# Why: both enqueues run after a commit, and nothing tried them again. A lost clock kept the
#   participant from every later mail about the conversation (a post starts no clock while one
#   runs); a lost row was never sent, while the participant's mark said it was.
# How: the posts are written through the actor the page uses, the enqueue is made to fail
#   where it fails in production, the jobs run from their serialized form at the time they
#   were enqueued for, and the mail is read as delivered.
RSpec.describe Conversations::MailSweepJob, :ci_guard, :conversations_on, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:author) { member_of(organisation) }
  let(:reader) { member_of(organisation) }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget') }
  let(:start) { Time.zone.local(2026, 12, 8, 9, 0, 0) }
  let(:mail_job) { Conversations::MailJob }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    ActionMailer::Base.deliveries.clear
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(org)
    user = create(:user)
    create(:membership, user: user, organisation: org, role: create(:role, organisation: org))
    User.find(user.id)
  end

  def write(body, at:)
    travel_to(at)
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                             params: { body: body }, current_user: author)
    expect(result).to be_success
    result.resource
  end

  def participant = conversation.conversation_participants.find_by!(user_id: reader.id)

  def email_rows
    Notification.where(notifiable: conversation, channel: Notifications::Constants::CHANNEL_EMAIL)
  end

  def jobs(klass) = enqueued_jobs.select { |job| job[:job] == klass }

  def sweep(at:)
    travel_to(at)
    clear_enqueued_jobs
    described_class.perform_now
  end

  # Runs every job that is due, as the worker would, from its serialized form.
  def run_due(at: Time.current)
    travel_to(at)
    perform_enqueued_jobs(only: [mail_job, EmailDeliveryJob], at: Time.current.to_f)
  end

  describe 'a clock whose job was lost' do
    before do
      allow(Rails.error).to receive(:report)
      configured = instance_double(ActiveJob::ConfiguredJob)
      allow(configured).to receive(:perform_later).and_raise(ActiveJob::EnqueueError)
      allow(mail_job).to receive(:set).and_call_original
      allow(mail_job).to receive(:set).with(wait: mail_job::FIRST_WAIT).and_return(configured)
    end

    it 'gets its job again once it is older than a running clock can be, and the mail goes' do
      first = write('Erste Nachricht', at: start + 1.minute)
      expect(participant.mail_open_since).to eq(first.created_at)

      sweep(at: first.created_at + mail_job::CLOCK_LOST_AFTER - 1.second)
      expect(jobs(mail_job)).to be_empty

      sweep(at: first.created_at + mail_job::CLOCK_LOST_AFTER + 1.second)
      expect(jobs(mail_job).size).to eq(1)

      run_due
      expect(email_rows.sole.payload['post_ids']).to eq([first.id])
      expect(participant.mail_open_since).to be_nil
      run_due
      expect(ActionMailer::Base.deliveries.size).to eq(1)
    end

    # An erased account is no user (User is soft-deleted), so its job cannot load it
    # and is discarded, and nothing else closes its clock. Left open, such clocks
    # stood first in every run and hid the clocks behind them.
    it 'closes the clocks of erased accounts and reaches the clocks behind them' do
      stub_const("#{described_class.name}::BATCH", 1)
      erased = Prosopite.pause do
        Array.new(2) { member_of(organisation) }.each do |user|
          create(:conversation_participant, conversation: conversation, user: user)
        end
      end
      first = write('Erste Nachricht', at: start + 1.minute)
      erased_clocks = conversation.conversation_participants.where(user_id: erased.map(&:id))
      erased_clocks.update_all(mail_open_since: first.created_at - 1.minute)
      User.where(id: erased.map(&:id)).update_all(deleted_at: Time.current)

      sweep(at: first.created_at + mail_job::CLOCK_LOST_AFTER + 1.second)

      expect(jobs(mail_job).map { |job| job[:args].last['_aj_globalid'] }).to eq([reader.to_global_id.to_s])
      expect(erased_clocks.reload.pluck(:mail_open_since)).to eq([nil, nil])
    end

    it 'gets a job that sends nothing when the reader read meanwhile' do
      first = write('Erste Nachricht', at: start + 1.minute)
      Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                        up_to: first.id)

      sweep(at: first.created_at + mail_job::CLOCK_LOST_AFTER + 1.second)
      run_due

      expect(email_rows).to be_empty
      expect(participant.mail_open_since).to be_nil
    end
  end

  it 'leaves a running clock alone' do
    reader.update_columns(last_seen_at: start)
    write('Erste Nachricht', at: start + 1.minute)

    sweep(at: start + 30.minutes)

    expect(jobs(mail_job)).to be_empty
  end

  describe 'an email row that never reached EmailDeliveryJob' do
    let(:lost_after) { described_class::HAND_OVER_LOST_AFTER }

    def lost_row
      allow(Rails.error).to receive(:report)
      allow(EmailDeliveryJob).to receive(:perform_later).and_raise(ActiveJob::EnqueueError)
      write('Erste Nachricht', at: start + 1.minute)
      run_due(at: start + 6.minutes)
      allow(EmailDeliveryJob).to receive(:perform_later).and_call_original
      email_rows.sole.tap { |row| expect(row.state).to eq('queued') }
    end

    it 'is handed over again once it waited longer than a hand-over can, and the mail goes' do
      row = lost_row

      sweep(at: row.created_at + lost_after - 1.second)
      expect(jobs(EmailDeliveryJob)).to be_empty

      sweep(at: row.created_at + lost_after + 1.second)
      expect(jobs(EmailDeliveryJob).map { |job| job[:args] }).to eq([[row.id]])

      run_due
      expect(ActionMailer::Base.deliveries.size).to eq(1)
      expect(row.reload.state).to eq('sent')
    end

    it 'is not handed over when EmailDeliveryJob would not send it' do
      row = lost_row
      expect(Actors::SetConversationMail.call(current_user: User.find(reader.id), choice: 'never')).to be_success

      sweep(at: row.created_at + lost_after + 1.second)

      expect(jobs(EmailDeliveryJob)).to be_empty
    end

    # Half an hour late, the reader has often met the messages in Lalabase: a
    # mail about them then tells nothing new, as for a lost clock.
    it 'is not handed over when the reader read the messages it carries meanwhile' do
      row = lost_row
      result = Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id),
                                                 current_user: User.find(reader.id),
                                                 up_to: row.payload['last_post_id'])
      expect(result).to be_success

      sweep(at: row.created_at + lost_after + 1.second)

      expect(jobs(EmailDeliveryJob)).to be_empty
    end

    it 'is not handed over once it is older than a day' do
      row = lost_row

      sweep(at: row.created_at + described_class::HAND_OVER_GIVEN_UP_AFTER + 1.second)

      expect(jobs(EmailDeliveryJob)).to be_empty
    end

    # Rows the job leaves queued on purpose stay in the window for a day. Read
    # first and asked one by one, a run's worth of them hid every lost row
    # behind them until it was given up.
    it 'is reached behind more rows EmailDeliveryJob would not send than one run takes' do
      stub_const("#{described_class.name}::BATCH", 2)
      row = lost_row
      outsider = member_of(organisation)
      Array.new(3) do
        create(:notification, recipient: outsider, organisation: organisation, actor: author,
                              notifiable: conversation, created_at: start, updated_at: start,
                              event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                              channel: Notifications::Constants::CHANNEL_EMAIL, state: 'queued')
      end

      sweep(at: row.created_at + lost_after + 1.second)

      expect(jobs(EmailDeliveryJob).map { |job| job[:args] }).to eq([[row.id]])
    end

    it 'hands over no more than one run takes' do
      stub_const("#{described_class.name}::BATCH", 1)
      row = lost_row
      other = create(:notification, recipient: reader, organisation: organisation, actor: author,
                                    notifiable: conversation, created_at: row.created_at + 1.second,
                                    updated_at: row.created_at + 1.second,
                                    event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                                    channel: Notifications::Constants::CHANNEL_EMAIL, state: 'queued')

      sweep(at: other.created_at + lost_after + 1.second)
      expect(jobs(EmailDeliveryJob).map { |job| job[:args] }).to eq([[row.id]])
    end

    # A row that raises stays in the window for a day, the oldest first: raised,
    # it ended every run there, and no row behind it was handed over.
    it 'is handed over behind a row whose question raised, which is reported (in production)' do
      row = lost_row
      broken = create(:notification, recipient: reader, organisation: organisation, actor: author,
                                     notifiable: conversation, created_at: start, updated_at: start,
                                     event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                                     channel: Notifications::Constants::CHANNEL_EMAIL, state: 'queued')
      allow(EmailDeliveryJob).to receive(:deliverable?).and_call_original
      allow(EmailDeliveryJob).to receive(:deliverable?).with(having_attributes(id: broken.id))
                                                       .and_raise(NoMethodError, 'broken row')
      allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)

      sweep(at: row.created_at + lost_after + 1.second)

      expect(jobs(EmailDeliveryJob).map { |job| job[:args] }).to eq([[row.id]])
      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(NoMethodError), hash_including(context: { notification_id: broken.id }))
    end

    it 'raises an unexpected error outside production' do
      row = lost_row
      allow(EmailDeliveryJob).to receive(:deliverable?).and_raise(NoMethodError, 'broken row')

      expect { sweep(at: row.created_at + lost_after + 1.second) }.to raise_error(NoMethodError, 'broken row')
    end

    it 'is not handed over once EmailDeliveryJob picked it up (its mail log stands)' do
      row = lost_row
      EmailLog.create_for_notification!(row, initial_status: :queued)

      sweep(at: row.created_at + lost_after + 1.second)

      expect(jobs(EmailDeliveryJob)).to be_empty
    end

    # A deleted conversation takes its queued rows without a mail log along, so
    # nothing of it is left to hand over; a lost row of a living one still goes.
    it 'is nothing of a conversation that was deleted, beside a lost row of one that lives' do
      row = lost_row
      deleted_conversation = create(:conversation, creator: author, title: 'Altes Budget')
      [author, reader].each { |user| create(:conversation_participant, conversation: deleted_conversation, user: user) }
      allow(EmailDeliveryJob).to receive(:perform_later).and_raise(ActiveJob::EnqueueError)
      written = Actors::PostToConversation.call(conversation: Conversation.find(deleted_conversation.id),
                                                params: { body: 'Alte Nachricht' }, current_user: author)
      expect(written).to be_success
      run_due(at: Time.current + mail_job::FIRST_WAIT)
      allow(EmailDeliveryJob).to receive(:perform_later).and_call_original
      gone = Notification.find_by!(notifiable: deleted_conversation, channel: Notifications::Constants::CHANNEL_EMAIL)

      deleted = Prosopite.pause do
        Actors::DestroyConversation.call(conversation: Conversation.find(deleted_conversation.id),
                                         current_user: author)
      end
      expect(deleted).to be_success

      sweep(at: gone.created_at + lost_after + 1.second)

      expect(jobs(EmailDeliveryJob).map { |job| job[:args] }).to eq([[row.id]])
      expect(Notification.exists?(gone.id)).to be(false)
    end
  end
end
