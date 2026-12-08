# frozen_string_literal: true

require 'rails_helper'

# What: the one mail about a conversation that collects what a participant has not read.
#   A post starts a clock for every reader whose clock does not run and enqueues the job
#   five minutes later; later posts do not move it. The job closes without a mail when
#   nothing is unread any more, when the person no longer reads the conversation, when
#   their setting says "never", when they muted it, or when conversations are switched
#   off; it comes back while the person is in Lalabase and the hour is not over;
#   otherwise it writes one email row with the posts it carries, and the mail goes.
# Why: a mail carries the text of the messages out of Lalabase. It must go only to
#   somebody who reads the conversation when it leaves, only once per post, and the mail
#   log of the instance must not keep what it said.
# How the examples are built: every "no mail" stands next to the same setup sending one
#   (the first example of each group), the posts are written through the actor the page
#   uses, the jobs run from their serialized form at the time they were enqueued for, and
#   the mail and its log are read as delivered and as stored.
RSpec.describe Conversations::MailJob, :ci_guard, :conversations_on, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member_of(organisation, name: %w[Anna Autorin]) }
  let(:reader) { member_of(organisation, name: %w[Ben Leser]) }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord GmbH') }
  let(:start) { Time.zone.local(2026, 12, 8, 9, 0, 0) }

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

  def member_of(org, name:)
    user = create(:user, first_name: name.first, last_name: name.last)
    create(:membership, user: user, organisation: org, role: create(:role, organisation: org))
    User.find(user.id)
  end

  def write(body, as: author, at: Time.current)
    travel_to(at)
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                             params: { body: body }, current_user: as)
    expect(result).to be_success
    result.resource
  end

  def participant(user)
    conversation.conversation_participants.find_by!(user_id: user.id)
  end

  def mail_jobs_for(user)
    gid = user.to_global_id.to_s
    enqueued_jobs.select { |job| job[:job] == described_class && job[:args].last['_aj_globalid'] == gid }
  end

  # Runs the mail jobs that are due at `at`, as the worker would, from their serialized form.
  def run_mail_jobs(at:)
    travel_to(at)
    perform_enqueued_jobs(only: described_class, at: Time.current.to_f)
  end

  def email_rows
    Notification.where(notifiable: conversation, channel: Notifications::Constants::CHANNEL_EMAIL).order(:created_at)
  end

  def deliver_mails
    perform_enqueued_jobs(only: EmailDeliveryJob)
  end

  describe 'the clock' do
    it 'starts with the first post for each reader and enqueues the job five minutes later' do
      first = write('Hier ist der Stand.', at: start + 1.minute)

      expect(participant(reader).mail_open_since).to eq(first.created_at)
      expect(participant(author).mail_open_since).to be_nil
      expect(mail_jobs_for(reader).map { |job| Time.zone.at(job[:at]) }).to eq([first.created_at + 5.minutes])
      expect(mail_jobs_for(author)).to be_empty
    end

    it 'is not moved by a later post, which enqueues no second job' do
      first = write('Erste Nachricht', at: start + 1.minute)
      write('Zweite Nachricht', at: start + 3.minutes)

      expect(participant(reader).mail_open_since).to eq(first.created_at)
      expect(mail_jobs_for(reader).size).to eq(1)
    end

    [ActiveRecord::ConnectionNotEstablished, ActiveJob::EnqueueError].each do |error|
      it "leaves the message written and the clock running when the job cannot be enqueued (#{error})" do
        configured = instance_double(ActiveJob::ConfiguredJob)
        allow(configured).to receive(:perform_later).and_raise(error)
        allow(described_class).to receive(:set).and_return(configured)
        allow(Rails.error).to receive(:report)

        post = nil
        expect { post = write('Erste Nachricht', at: start + 1.minute) }.to change(ConversationPost, :count).by(1)

        expect(described_class).to have_received(:set).with(wait: described_class::FIRST_WAIT)
        expect(Rails.error).to have_received(:report)
          .with(an_instance_of(error), hash_including(handled: true, source: 'conversations.mail_job'))
        expect(participant(reader).mail_open_since).to eq(post.created_at)
      end
    end

    it 'starts again with the next post when it ran longer than a lost job could' do
      write('Erste Nachricht', at: start + 1.minute)
      clear_enqueued_jobs
      later = write('Zweite Nachricht', at: start + 1.minute + described_class::CLOCK_LOST_AFTER + 1.second)

      expect(participant(reader).mail_open_since).to eq(later.created_at)
      expect(mail_jobs_for(reader).size).to eq(1)
    end
  end

  describe 'one mail for what is unread' do
    it 'collects every post of the open clock into one mail, and the mail goes' do
      first = write('Erste Nachricht', at: start + 1.minute)
      second = write('Zweite Nachricht', at: start + 3.minutes)

      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows.count).to eq(1)
      row = email_rows.first
      expect(row.recipient_id).to eq(reader.id)
      expect(row.payload['post_ids']).to eq([first.id, second.id])
      expect(row.group_count).to eq(2)
      expect(participant(reader).mailed_up_to_position).to eq(second.position)
      expect(participant(reader).mail_open_since).to be_nil

      deliver_mails
      expect(ActionMailer::Base.deliveries.size).to eq(1)
      mail = ActionMailer::Base.deliveries.first
      expect(mail.to).to eq([reader.email])
      expect(mail.text_part.decoded).to include('Erste Nachricht', 'Zweite Nachricht')
    end

    it 'carries only the posts no earlier mail carried' do
      write('Erste Nachricht', at: start + 1.minute)
      run_mail_jobs(at: start + 6.minutes)
      later = write('Dritte Nachricht', at: start + 10.minutes)

      expect(participant(reader).mail_open_since).to eq(later.created_at)
      run_mail_jobs(at: start + 15.minutes)

      expect(email_rows.count).to eq(2)
      expect(email_rows.last.payload['post_ids']).to eq([later.id])
    end

    it 'runs once for an open clock: a second run of the job sends nothing more' do
      write('Erste Nachricht', at: start + 1.minute)
      run_mail_jobs(at: start + 6.minutes)

      described_class.perform_now(Conversation.find(conversation.id), reader)

      expect(email_rows.count).to eq(1)
    end
  end

  describe 'no mail' do
    it 'when the reader read the posts before it was due, and the clock closes' do
      first = write('Erste Nachricht', at: start + 1.minute)
      Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                        up_to: first.id)

      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows).to be_empty
      expect(participant(reader).mail_open_since).to be_nil
    end

    # The job of the first post finds only a later one unread, written a moment ago: the
    # clock follows that post, and its five minutes count from it, for every setting.
    { 'always' => 'always', 'when_away' => 'when_away and away' }.each do |setting, label|
      it "before five minutes after the message that stayed unread (#{label})" do
        reader.notification_settings.update_conversation_mail(setting)
        first = write('Erste Nachricht', at: start + 1.minute)
        Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                          up_to: first.id)
        later = write('Spätere Nachricht', at: start + 6.minutes - 2.seconds)

        clear_enqueued_jobs
        travel_to(start + 6.minutes)
        described_class.perform_now(Conversation.find(conversation.id), User.find(reader.id))

        expect(email_rows).to be_empty
        expect(participant(reader).mail_open_since).to eq(later.created_at)
        expect(mail_jobs_for(reader).map { |job| Time.zone.at(job[:at]) }).to eq([later.created_at + 5.minutes])

        run_mail_jobs(at: later.created_at + 5.minutes)
        expect(email_rows.sole.payload['post_ids']).to eq([later.id])
      end
    end

    it 'for the posts the reader read, while a later one still goes, five minutes after it' do
      first = write('Erste Nachricht', at: start + 1.minute)
      second = write('Zweite Nachricht', at: start + 2.minutes)
      Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                        up_to: first.id)

      run_mail_jobs(at: start + 6.minutes)
      expect(email_rows).to be_empty

      run_mail_jobs(at: second.created_at + 5.minutes)
      expect(email_rows.sole.payload['post_ids']).to eq([second.id])
    end

    it 'when the reader was removed from the conversation before it was due' do
      write('Erste Nachricht', at: start + 1.minute)
      participant(reader).destroy!

      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows).to be_empty
    end

    it 'when the reader was deactivated in the organisation before it was due' do
      write('Erste Nachricht', at: start + 1.minute)
      Membership.find_by!(organisation: organisation, user: reader).update!(active: false)

      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows).to be_empty
      expect(participant(reader).mail_open_since).to be_nil
    end

    it 'when the reader was removed after the row was written and before the mail left' do
      write('Erste Nachricht', at: start + 1.minute)
      run_mail_jobs(at: start + 6.minutes)
      expect(email_rows.count).to eq(1)
      participant(reader).destroy!

      deliver_mails

      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it 'when the setting says "never"' do
      reader.notification_settings.update_conversation_mail('never')
      write('Erste Nachricht', at: start + 1.minute)

      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows).to be_empty
      expect(participant(reader).mail_open_since).to be_nil
    end

    it 'when the reader muted the conversation' do
      NotificationSubscription.create!(user: reader, subscribable: conversation, mode: 'mute',
                                       organisation: organisation)
      write('Erste Nachricht', at: start + 1.minute)

      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows).to be_empty
      expect(participant(reader).mail_open_since).to be_nil
    end

    it 'after a complaint about an earlier mail, until the person chooses again' do
      write('Erste Nachricht', at: start + 1.minute)
      run_mail_jobs(at: start + 6.minutes)
      deliver_mails
      log = EmailLog.find_by!(notification: email_rows.sole)
      EmailLog.record_complaint!(log.provider_message_id, { type: 'abuse' })

      write('Zweite Nachricht', at: start + 10.minutes)
      run_mail_jobs(at: start + 15.minutes)
      expect(email_rows.count).to eq(1)
      expect(User.find(reader.id).notification_settings.conversation_mail).to eq('never')

      User.find(reader.id).notification_settings.update_conversation_mail('when_away')
      write('Dritte Nachricht', at: start + 20.minutes)
      run_mail_jobs(at: start + 25.minutes)
      expect(email_rows.count).to eq(2)
    end

    it 'when conversations are switched off in the organisation' do
      write('Erste Nachricht', at: start + 1.minute)
      switch_conversations(on: false)

      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows).to be_empty
      expect(participant(reader).mail_open_since).to be_nil
    end
  end

  describe 'a reader who is in Lalabase' do
    before { reader.update_columns(last_seen_at: start) }

    def seen_now
      reader.update_columns(last_seen_at: Time.current)
    end

    it 'gets the mail once a post stayed unread for the hour, and the job comes back until then' do
      first = write('Erste Nachricht', at: start + 1.minute)

      seen_now
      run_mail_jobs(at: start + 6.minutes)
      expect(email_rows).to be_empty
      expect(mail_jobs_for(reader).map { |job| Time.zone.at(job[:at]) }).to eq([start + 11.minutes])

      travel_to(start + 58.minutes)
      seen_now
      clear_enqueued_jobs
      described_class.perform_now(Conversation.find(conversation.id), User.find(reader.id))
      expect(email_rows).to be_empty
      expect(mail_jobs_for(reader).map { |job| Time.zone.at(job[:at]) }).to eq([first.created_at + 1.hour])

      run_mail_jobs(at: first.created_at + 1.hour)
      expect(email_rows.count).to eq(1)
    end

    it 'counts the hour from the message that stayed unread, not from one read since' do
      first = write('Erste Nachricht', at: start + 1.minute)
      seen_now
      run_mail_jobs(at: start + 6.minutes)
      Actors::MarkConversationRead.call(conversation: Conversation.find(conversation.id), current_user: reader,
                                        up_to: first.id)
      later = write('Spätere Nachricht', at: start + 56.minutes)

      travel_to(first.created_at + 1.hour)
      seen_now
      clear_enqueued_jobs
      described_class.perform_now(Conversation.find(conversation.id), User.find(reader.id))

      expect(email_rows).to be_empty
      expect(participant(reader).mail_open_since).to eq(later.created_at)
      expect(mail_jobs_for(reader).map { |job| Time.zone.at(job[:at]) }).to eq([Time.current + 5.minutes])

      run_mail_jobs(at: later.created_at + 1.hour)
      expect(email_rows.sole.payload['post_ids']).to eq([later.id])
    end

    it 'gets the mail after five minutes with the setting "always"' do
      reader.notification_settings.update_conversation_mail('always')
      write('Erste Nachricht', at: start + 1.minute)

      seen_now
      run_mail_jobs(at: start + 6.minutes)

      expect(email_rows.count).to eq(1)
    end

    it 'gets the mail after five minutes once they left' do
      write('Erste Nachricht', at: start + 1.minute)

      run_mail_jobs(at: start + 10.minutes)

      expect(reader.reload).not_to be_online
      expect(email_rows.count).to eq(1)
    end
  end

  describe 'the mail log' do
    it 'keeps no body and a neutral subject' do
      write('Vertraulicher Satz über das Budget', at: start + 1.minute)
      run_mail_jobs(at: start + 6.minutes)

      deliver_mails

      mail = ActionMailer::Base.deliveries.sole
      expect(mail.subject).to include('Budget Nord GmbH')
      log = EmailLog.find_by!(notification: email_rows.sole)
      expect(log.status).to eq('sent')
      expect([log.body_html, log.body_text, log.body_preview]).to all(be_nil)
      neutral = Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED.humanize
      expect([log.subject, log.metadata['subject']]).to eq([neutral, neutral])
      stored = [log.subject, log.metadata.to_json].join(' ')
      expect(stored).not_to include('Budget Nord GmbH')
      expect(stored).not_to include('Vertraulicher Satz')
    end
  end
end
