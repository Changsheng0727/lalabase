# frozen_string_literal: true

require 'rails_helper'

# A relay that takes the connection and never answers holds a worker thread up
# to the client's timeouts on every attempt. Pushes share the queue and the
# threads with the fanout and the mails, so at most one push runs at a time:
# the next one waits blocked and takes no second thread. This runs through the
# real Solid Queue adapter and the bulk enqueue Notifications::PushAnnounce
# uses, because only an enqueue shows that the limit is read (see
# spec/jobs/solid_queue_concurrency_spec.rb).
RSpec.describe Notifications::PushDeliveryJob, 'concurrency' do
  around do |example|
    previous = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :solid_queue
    example.run
  ensure
    ActiveJob::Base.queue_adapter = previous
  end

  # The enqueue reads Solid Queue's own tables once per limited job; that is
  # the queue backend, not app code (see spec/jobs/solid_queue_concurrency_spec.rb).
  before { Prosopite.pause }

  after { Prosopite.resume }

  def push_rows
    SolidQueue::Job.where(class_name: described_class.name)
  end

  it 'lets one push run and keeps the others blocked, whatever their row and subscription' do
    jobs = Array.new(3) do
      described_class.new(notification_id: SecureRandom.uuid, push_subscription_id: SecureRandom.uuid)
    end

    ActiveJob.perform_all_later(jobs)

    expect(push_rows.count).to eq(3)
    expect(SolidQueue::ReadyExecution.where(job_id: push_rows.select(:id)).count).to eq(1)
    expect(SolidQueue::BlockedExecution.where(job_id: push_rows.select(:id)).count).to eq(2)
  end

  it 'leaves the fanout on the same queue alone' do
    ActiveJob.perform_all_later([described_class.new(notification_id: SecureRandom.uuid,
                                                     push_subscription_id: SecureRandom.uuid)])
    2.times { OutboxConsumeJob.perform_later(SecureRandom.uuid) }

    fanout = SolidQueue::Job.where(class_name: 'OutboxConsumeJob')
    expect(fanout.count).to eq(2)
    expect(SolidQueue::ReadyExecution.where(job_id: fanout.select(:id)).count).to eq(2)
  end
end
