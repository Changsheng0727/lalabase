# frozen_string_literal: true

require 'rails_helper'

# What: Notifications::AnnounceRows tells the recipients of new inbox rows that
#   the rows are there (the banner and the unread count of each), after the
#   write that made them committed.
# Why: it runs after the commit, inside the request that wrote. A broadcast
#   that raised there turned a written reply into "not sent" (the author sent
#   it again) and kept everything registered behind it from running. So a row
#   that cannot be announced is reported, never raised, and does not keep the
#   other rows from being told.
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
  def announcing(failing: [])
    tried = []
    allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, announced, **options|
      original.call(announced, **options).tap do |service|
        allow(service).to receive(:broadcast_creation) do
          tried << [announced.id, ActsAsTenant.current_tenant&.id]
          raise ActiveRecord::ConnectionNotEstablished, 'queue database away' if failing.include?(announced)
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

  it 'has nothing to say for no rows' do
    tried = announcing

    expect(described_class.call(rows: [], organisation: organisation)).to be_nil
    expect(tried).to be_empty
  end
end
