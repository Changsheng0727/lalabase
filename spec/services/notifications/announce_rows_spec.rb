# frozen_string_literal: true

require 'rails_helper'

# What: Notifications::AnnounceRows tells the recipients of new inbox rows that
#   the rows are there (the banner and the unread count of each), after the
#   write that made them committed.
# Why: it runs after the commit, inside the request that wrote. A broadcast
#   that raised there turned a written reply into "not sent" (the author sent
#   it again) and kept everything registered behind it from running. So a row
#   that cannot be announced (database or queue away) is reported, never
#   raised, and does not keep the other rows from being told. A review then
#   found every error swallowed that way, a bug in the banner included: no spec
#   could see one. A bug raises outside production, as in an actor.
RSpec.describe Notifications::AnnounceRows, type: :service do
  let(:organisation) { create(:organisation) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let(:ticket) { ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project) } }
  let(:rows) { Array.new(3) { row } }

  def row
    ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: create(:user), notifiable: ticket, organisation: organisation, channel: 'in_app')
    end
  end

  # Every row the service tried to announce, with the tenant set at that moment.
  def announcing(failing: [], error: ActiveRecord::ConnectionNotEstablished.new('queue database away'))
    tried = []
    allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, announced, **options|
      original.call(announced, **options).tap do |service|
        allow(service).to receive(:broadcast_creation) do
          tried << [announced.id, ActsAsTenant.current_tenant&.id]
          raise error if failing.include?(announced)
        end
      end
    end
    tried
  end

  before { allow(Rails.error).to receive(:report) }

  it 'announces every row under the tenant of the rows, also when the caller set none' do
    tried = announcing
    ActsAsTenant.current_tenant = nil

    described_class.call(rows: rows, organisation: organisation)

    expect(tried).to eq(rows.map { |each_row| [each_row.id, organisation.id] })
    expect(ActsAsTenant.current_tenant).to be_nil
    expect(Rails.error).not_to have_received(:report)
  end

  it 'reports a row that cannot be announced, raises nothing and tells the others' do
    tried = announcing(failing: [rows.first])

    expect { described_class.call(rows: rows, organisation: organisation) }.not_to raise_error

    expect(tried.map(&:first)).to eq(rows.map(&:id))
    expect(Rails.error).to have_received(:report).once.with(
      an_instance_of(ActiveRecord::ConnectionNotEstablished),
      hash_including(handled: true, source: 'notifications.announce_rows', context: { notification_id: rows.first.id })
    )
  end

  it 'treats a connection that broke during the query as the database away' do
    tried = announcing(failing: [rows.second], error: ActiveRecord::ConnectionFailed.new('server closed the connection'))

    expect { described_class.call(rows: rows, organisation: organisation) }.not_to raise_error

    expect(tried.map(&:first)).to eq(rows.map(&:id))
    expect(Rails.error).to have_received(:report).once
  end

  it 'raises a bug outside production, as an actor raises what it did not expect' do
    announcing(failing: [rows.first], error: NoMethodError.new("undefined method 'title' for nil"))

    expect { described_class.call(rows: rows, organisation: organisation) }.to raise_error(NoMethodError)
    expect(Rails.error).not_to have_received(:report)
  end

  it 'reports a bug in production like a failed transport, and tells the others' do
    allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)
    tried = announcing(failing: [rows.first], error: NoMethodError.new("undefined method 'title' for nil"))

    expect { described_class.call(rows: rows, organisation: organisation) }.not_to raise_error

    expect(tried.map(&:first)).to eq(rows.map(&:id))
    expect(Rails.error).to have_received(:report).once.with(
      an_instance_of(NoMethodError), hash_including(handled: true, source: 'notifications.announce_rows')
    )
  end

  it 'has nothing to say for no rows' do
    tried = announcing

    expect(described_class.call(rows: [], organisation: organisation)).to be_nil
    expect(tried).to be_empty
  end
end
