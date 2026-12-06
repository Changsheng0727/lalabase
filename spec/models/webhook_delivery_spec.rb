# frozen_string_literal: true

require 'rails_helper'

# The dedupe of the repository webhook lives in the unique index on
# (repository_id, delivery_id); WebhookDelivery.record_first is its one writer.
RSpec.describe WebhookDelivery do
  let(:organisation) { create(:organisation, code_indexing_enabled: true) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  def repository_named(full_name)
    ActsAsTenant.with_tenant(organisation) do
      create(:project_repository, project: project, organisation: organisation, full_name: full_name)
    end
  end

  let(:repository) { repository_named('acme/backend') }

  def record(repo = repository, delivery_id: 'delivery-1')
    described_class.record_first(repository: repo, delivery_id: delivery_id, event: 'push')
  end

  it 'returns the id of a new delivery and nil for the same delivery again' do
    first = record
    expect(first).to be_present
    expect(record).to be_nil

    expect(described_class.pluck(:id, :delivery_id, :event)).to eq([[first, 'delivery-1', 'push']])
    expect(described_class.find(first).received_at).to be_within(1.minute).of(Time.current)
  end

  it 'counts a delivery id per repository' do
    other = repository_named('acme/frontend')

    expect(record).to be_present
    expect(record(other)).to be_present
  end

  it 'leaves with its repository' do
    record
    ActsAsTenant.with_tenant(organisation) { repository.destroy! }

    expect(described_class.count).to eq(0)
  end
end
