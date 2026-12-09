# frozen_string_literal: true

require 'rails_helper'

# What: Notifications::PushDeliveryJob, one inbox row to one push subscription:
#   the checks it asks when it runs, what it does with each answer of the push
#   relay, and what it writes to the log.
# Why: the job runs after the row was written, a retry later still. By then the
#   row may be read, the token revoked, the person locked out, the address
#   pointing inward, the instance switched off. Each of these must stop the
#   push, and none of them may stop a push that is due. The address names a
#   device and the row names a person's work: neither belongs in a log.
# How: real rows, tokens and subscriptions; the job run as a job runs (no
#   tenant, Active Job's perform_now, Solid Queue for a retry). Only the POST
#   itself is a stub (Notifications::PushClient has its own spec), so an
#   example sets the status the relay answers. Every refusal is followed, in the
#   same example, by the same row delivered once the one condition is undone.
RSpec.describe Notifications::PushDeliveryJob, :ci_guard do
  include ActiveSupport::Testing::TimeHelpers

  # A retry is read from Solid Queue, the adapter of the test environment.
  # Pinned here: a spec that switches the adapter to :test and does not put it
  # back would leave this file reading an empty queue.
  around do |example|
    previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :solid_queue
    example.run
  ensure
    ActiveJob::Base.queue_adapter = previous_adapter
  end

  # Planted, so the log examples can look for them.
  let(:device_part) { 'feedfacecafebeef' * 4 }
  let(:endpoint) { "https://push.example.com/push/v1/apns/sandbox/#{device_part}" }
  let(:planted_title) { 'Planted ticket title for the log' }
  let(:planted_message) { 'Planted message words for the log' }
  let(:organisation) { create(:organisation) }

  before { ActsAsTenant.current_tenant = organisation }

  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:reader) { member_of(organisation) }
  let(:actor) { member_of(organisation) }
  let(:ticket) { create(:ticket, project: project, organisation: organisation, creator: actor, title: planted_title) }
  let(:token) { create(:personal_access_token, :app_session, user: reader) }
  let!(:subscription) { create(:push_subscription, personal_access_token: token, user: reader, endpoint: endpoint) }
  let(:relay_answers) { [201] }
  let(:sent) { [] }

  before do
    allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['push.example.com'])
    allow(Notifications::PushClient).to receive(:call) do |endpoint:, row_id:|
      sent << [endpoint, row_id]
      relay_answers.size > 1 ? relay_answers.shift : relay_answers.first
    end
  end

  after do
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  def member_of(org, role: admin_role)
    create(:user).tap do |user|
      create(:membership, user: user, organisation: org, role: role, active: true)
    end
  end

  # A comment on the ticket, unread, in the app: a row that pushes.
  def comment_row(**attributes)
    payload = { 'action' => 'post_added', 'activity_id' => SecureRandom.uuid, 'parameters' => {},
                'message' => planted_message, 'actor_name' => 'Example Person' }
    create(:notification, recipient: reader, organisation: organisation, project: project, notifiable: ticket,
                          actor: actor, event_type: 'ticket_commented', channel: 'in_app', payload: payload,
                          created_at: Time.current, **attributes)
  end

  # As a worker runs it: without a tenant. An example runs the job more than
  # once on purpose; the job itself has no loop, so the repeats are the spec's.
  def run(row, with: subscription)
    ActsAsTenant.current_tenant = nil
    Prosopite.pause { described_class.perform_now(notification_id: row.id, push_subscription_id: with.id) }
  ensure
    ActsAsTenant.current_tenant = organisation
  end

  # The same with bare ids, for a subscription or a row that is not there.
  def run_ids(notification_id, push_subscription_id)
    ActsAsTenant.current_tenant = nil
    Prosopite.pause { described_class.perform_now(notification_id: notification_id, push_subscription_id: push_subscription_id) }
  ensure
    ActsAsTenant.current_tenant = organisation
  end

  # The retries Solid Queue holds, run as its worker runs them (the serialized
  # job, with its count of attempts), until none is left. The loop is the
  # spec's, so are its repeated reads.
  def run_queued_retries
    ActsAsTenant.current_tenant = nil
    Prosopite.pause do
      (described_class::RETRY_ATTEMPTS + 1).times do
        queued = SolidQueue::Job.find_by(class_name: described_class.name)
        break unless queued

        data = queued.arguments
        queued.destroy
        ActiveJob::Base.execute(data)
      end
    end
  ensure
    ActsAsTenant.current_tenant = organisation
  end

  def delivered_rows
    sent.map(&:last)
  end

  def queued_retries
    SolidQueue::Job.where(class_name: described_class.name).count
  end

  # Check 15: everything is asked again when the job runs.
  describe 'the checks at send time' do
    it 'sends a comment row to the address of the subscription, with the row id only' do
      row = comment_row

      run(row)

      expect(sent).to eq([[endpoint, row.id]])
    end

    it 'sends nothing for a read row, and the same row once it is unread again' do
      row = comment_row(state: 'read', read_at: 1.minute.ago)

      run(row)
      expect(sent).to be_empty

      row.update!(state: 'queued', read_at: nil)
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing for an archived row, and the same row once it is back in the inbox' do
      row = comment_row(state: 'archived', read_at: 1.minute.ago, archived_at: 1.minute.ago)

      run(row)
      expect(sent).to be_empty

      row.update!(state: 'queued', read_at: nil, archived_at: nil)
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing through a token that does not reach the row, and the same row through one that does' do
      elsewhere = create(:organisation)
      ActsAsTenant.with_tenant(elsewhere) do
        create(:membership, user: reader, organisation: elsewhere, role: create(:admin_role, organisation: elsewhere),
                            active: true)
      end
      narrow_token = create(:personal_access_token, user: reader, organisations: [elsewhere])
      narrow = create(:push_subscription, personal_access_token: narrow_token, user: reader)
      row = comment_row

      run(row, with: narrow)
      expect(sent).to be_empty

      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it "sends nothing for another person's row, and the row to its own reader" do
      other = member_of(organisation)
      others = create(:push_subscription, personal_access_token: create(:personal_access_token, :app_session, user: other),
                                          user: other)
      row = comment_row

      run(row, with: others)
      expect(sent).to be_empty

      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing through a revoked token, and through the same token while it was valid' do
      row = comment_row
      token.update_columns(revoked_at: Time.current)

      run(row)
      expect(sent).to be_empty

      token.update_columns(revoked_at: nil)
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    # An owner may switch a personal token to read-only after its client
    # subscribed: such a token gets no push (and may not remove the
    # subscription itself; the purge does).
    it 'sends nothing through a token switched to read-only, and through the same token while it writes' do
      row = comment_row
      token.update_columns(read_only: true)

      run(row)
      expect(sent).to be_empty

      token.update_columns(read_only: false)
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing through an expired token, and through the same token before it expired' do
      row = comment_row
      token.update_columns(expires_at: 1.minute.ago)

      run(row)
      expect(sent).to be_empty

      token.update_columns(expires_at: 1.day.from_now)
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing to a person who may not sign in, and to the same person once they may again' do
      row = comment_row
      reader.update_columns(locked_at: Time.current)

      run(row)
      expect(sent).to be_empty

      reader.update_columns(locked_at: nil)
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing while the instance has push switched off, and the same row once it is on' do
      row = comment_row
      SystemSetting.set(:push_delivery_enabled, false)

      run(row)
      expect(sent).to be_empty

      SystemSetting.set(:push_delivery_enabled, true)
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing for a row the rule keeps in the inbox, and the same row as a comment' do
      row = comment_row
      row.update!(event_type: 'ticket_status_changed', payload: row.payload.merge('action' => 'status_changed'))

      run(row)
      expect(sent).to be_empty

      row.update!(event_type: 'ticket_commented', payload: row.payload.merge('action' => 'post_added'))
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing once the subscription is gone or the row is, and raises nothing' do
      row = comment_row

      expect { run_ids(row.id, SecureRandom.uuid) }.not_to raise_error
      expect { run_ids(SecureRandom.uuid, subscription.id) }.not_to raise_error
      expect(sent).to be_empty

      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    it 'sends nothing to an address that is no longer allowed, counts it, and sends to it while it is' do
      row = comment_row
      allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['other-push.example.com'])

      run(row)
      expect(sent).to be_empty
      expect(subscription.reload.failed_attempts).to eq(1)

      allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['push.example.com'])
      run(row)
      expect(delivered_rows).to eq([row.id])
    end

    # Production's rule: the host has to lead to public addresses, asked again
    # now. A failed name lookup looks the same, and it may fail for a moment,
    # so the job tries again later instead of counting a failure at once.
    it 'sends nothing to a host that points inward by now, tries again later, and sends once it points outward' do
      row = comment_row
      allow(Notifications::PushEndpoint).to receive(:local_hosts_allowed?).and_return(false)
      resolve_names('push.example.com' => ['127.0.0.1'])

      run(row)
      expect(sent).to be_empty
      expect(queued_retries).to eq(1)
      expect(subscription.reload.failed_attempts).to eq(0)

      resolve_names('push.example.com' => ['52.1.2.3'])
      run_queued_retries
      expect(delivered_rows).to eq([row.id])
    end

    it 'tries again after a name lookup that failed, and sends once the name resolves' do
      row = comment_row
      allow(Notifications::PushEndpoint).to receive(:local_hosts_allowed?).and_return(false)
      Lalabase::PublicAddress.resolver = ->(_hostname, timeout: nil) { raise SocketError, 'lookup failed' } # rubocop:disable Lint/UnusedBlockArgument

      run(row)
      expect(sent).to be_empty
      expect(queued_retries).to eq(1)
      expect(subscription.reload.failed_attempts).to eq(0)

      resolve_names('push.example.com' => ['52.1.2.3'])
      run_queued_retries
      expect(delivered_rows).to eq([row.id])
    end
  end

  # Check 18: what each answer of the relay does.
  describe 'the answers of the relay' do
    let(:start) { Time.zone.local(2026, 12, 1, 9, 0, 0) }

    before { travel_to(start) }
    after { travel_back }

    def failing_since(time, count)
      subscription.update_columns(failed_attempts: count, first_failed_at: time)
    end

    it 'marks a 201 as delivered and forgets the failures before it' do
      failing_since(start - 2.days, 3)

      run(comment_row)

      expect(subscription.reload).to have_attributes(last_delivered_at: start, failed_attempts: 0, first_failed_at: nil)
    end

    [404, 410].each do |status|
      it "deletes the subscription on a #{status}, and keeps it on a 201" do
        relay_answers.replace([201, status])
        row = comment_row

        run(row)
        expect(PushSubscription.exists?(subscription.id)).to be(true)

        run(row)
        expect(PushSubscription.exists?(subscription.id)).to be(false)
        expect(queued_retries).to eq(0)
      end
    end

    [429, 500, 503].each do |status|
      it "tries a #{status} again later and counts nothing yet; after the last of its attempts it counts one failure" do
        relay_answers.replace([status])
        row = comment_row

        expect { run(row) }.not_to raise_error
        expect(queued_retries).to eq(1)
        expect(SolidQueue::Job.find_by(class_name: described_class.name).scheduled_at).to be > start
        expect(subscription.reload).to have_attributes(failed_attempts: 0, first_failed_at: nil)

        run_queued_retries

        expect(sent.size).to eq(5) # the first try and four retries (RETRY_ATTEMPTS)
        expect(queued_retries).to eq(0)
        expect(subscription.reload).to have_attributes(failed_attempts: 1, first_failed_at: start)
      end
    end

    it 'tries a timeout and a failed connect again, as it tries a 503' do
      row = comment_row
      allow(Notifications::PushClient).to receive(:call).and_raise(Faraday::TimeoutError)
      run(row)
      allow(Notifications::PushClient).to receive(:call).and_raise(Faraday::ConnectionFailed, 'refused')
      run(row)

      expect(queued_retries).to eq(2)
      expect(subscription.reload.failed_attempts).to eq(0)
    end

    # Faraday's adapter turns only a list of socket errors into ConnectionFailed;
    # a host or network that is down, no IPv6 on this host or a firewall that
    # refuses leaves the client as the bare error. Here through the real client
    # and the adapter of the test environment (Net::HTTP); production's adapter
    # raises such errors from Lalabase::Llm::AddressRace.
    [Errno::EHOSTDOWN, Errno::ENETDOWN, Errno::EAFNOSUPPORT, Errno::EPERM].each do |error|
      it "tries a connect that failed with #{error.name} again, as it tries a failed connect" do
        allow(Notifications::PushClient).to receive(:call).and_call_original
        allow(TCPSocket).to receive(:open).and_raise(error)

        expect { run(comment_row) }.not_to raise_error
        expect(queued_retries).to eq(1)
        expect(subscription.reload).to have_attributes(failed_attempts: 0, first_failed_at: nil)
      end
    end

    described_class::LOCAL_FAULTS.each do |error|
      it "lets #{error.name}, a fault of this server, fail the job as a bug and count nothing" do
        allow(Notifications::PushClient).to receive(:call).and_call_original
        allow(TCPSocket).to receive(:open).and_raise(error)

        expect { run(comment_row) }.to raise_error(described_class::DeliveryFailed, error.name)
        expect(queued_retries).to eq(0)
        expect(subscription.reload).to have_attributes(failed_attempts: 0, first_failed_at: nil)
      end
    end

    [400, 413, 301].each do |status|
      it "does not try a #{status} again, reports it and counts one failure; a 201 is not reported" do
        allow(Rails.error).to receive(:report)
        relay_answers.replace([201, status])
        row = comment_row

        run(row)
        expect(Rails.error).not_to have_received(:report)

        run(row)
        expect(queued_retries).to eq(0)
        expect(subscription.reload).to have_attributes(failed_attempts: 1, first_failed_at: start)
        expect(Rails.error).to have_received(:report).with(
          an_instance_of(described_class::RelayRefused),
          hash_including(handled: true, source: 'notifications.push_delivery',
                         context: { push_subscription_id: subscription.id, status: status })
        ).once
      end
    end

    it 'keeps the time of the first failure while the failures go on' do
      relay_answers.replace([400])
      row = comment_row

      run(row)
      travel_to(start + 1.day)
      run(row)

      expect(subscription.reload).to have_attributes(failed_attempts: 2, first_failed_at: start)
    end

    it 'tries an address the socket found inward again, as a failed connect; after the last attempt it counts one failure' do
      allow(Notifications::PushClient).to receive(:call)
        .and_raise(Lalabase::Llm::PublicEndpointAdapter::EndpointNotPublicError, 'not public')

      expect { run(comment_row) }.not_to raise_error
      expect(queued_retries).to eq(1)
      expect(subscription.reload).to have_attributes(failed_attempts: 0, first_failed_at: nil)

      run_queued_retries

      expect(queued_retries).to eq(0)
      expect(subscription.reload).to have_attributes(failed_attempts: 1, first_failed_at: start)
    end

    it 'lets a bug in the client fail the job under its class name, without its text or cause' do
      allow(Notifications::PushClient).to receive(:call).and_raise(NoMethodError, "undefined method for #{endpoint}")

      expect { run(comment_row) }.to raise_error(described_class::DeliveryFailed) { |error|
        expect(error.message).to eq('NoMethodError')
        expect(error.cause).to be_nil
      }
      expect(queued_retries).to eq(0)
    end
  end

  # Check 19: the address and the row stay out of the log, whatever the outcome.
  describe 'the log' do
    # What the block writes to Rails.logger, which Active Job and Active Record
    # write to as well, at every level.
    def logged
      lines = StringIO.new
      sink = ActiveSupport::Logger.new(lines)
      sink.level = Logger::DEBUG
      Rails.logger.broadcast_to(sink)
      yield
      lines.string
    ensure
      Rails.logger.stop_broadcasting_to(sink)
    end

    def planted
      [endpoint, device_part, '/push/v1/apns/sandbox', planted_title, planted_message]
    end

    it 'names the subscription and the outcome, and neither the address nor anything of the row' do
      reports = []
      allow(Rails.error).to receive(:report) { |error, **options| reports << [error.message, options].inspect }
      row = comment_row

      log = logged do
        run(row)
        relay_answers.replace([400])
        run(row)
        relay_answers.replace([503])
        run(row)
        run_queued_retries
        allow(Notifications::PushClient).to receive(:call).and_raise(Faraday::ConnectionFailed, "no way to #{endpoint}")
        run(row)
        allow(Notifications::PushClient).to receive(:call).and_raise(ArgumentError, "bad #{endpoint}")
        expect { run(row) }.to raise_error(described_class::DeliveryFailed)
        allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return([])
        run(row)
        allow(Lalabase::InstanceSettings).to receive(:push_hosts).and_return(['push.example.com'])
        allow(Notifications::PushClient).to receive(:call).and_return(410)
        run(row)
      end

      # The log was written: the job's own lines and Active Job's.
      %w[delivered refused given_up address_refused gone].each do |outcome|
        expect(log).to include("[PushDelivery] subscription=#{subscription.id} outcome=#{outcome}")
      end
      expect(log).to include('Performing Notifications::PushDeliveryJob', 'Retrying Notifications::PushDeliveryJob')
      expect(reports).not_to be_empty
      # And it holds nothing planted.
      planted.each do |value|
        expect(log).not_to include(value)
        expect(reports.join).not_to include(value)
      end
      expect(SolidQueue::Job.where(class_name: described_class.name).pluck(:arguments).join).not_to include(device_part)
    end

    it 'logs a refusal by its reason, and nothing planted' do
      row = comment_row(state: 'read', read_at: 1.minute.ago)

      log = logged { run(row) }

      expect(log).to include("subscription=#{subscription.id} outcome=skipped detail=not_unread")
      planted.each { |value| expect(log).not_to include(value) }
    end
  end
end
