# frozen_string_literal: true

# One delivery of the repository webhook that was processed, by GitHub's delivery id
# (X-GitHub-Delivery). Webhooks::RepositoriesController records it right before it
# enqueues the reindex; the unique index on (repository_id, delivery_id) is the
# dedupe, so a redelivery of the same push, or two copies arriving at once, enqueue
# one job.
#
# Deliberately NOT acts_as_tenant: a webhook runs without a tenant and the repository
# is the only scope; its foreign key cascades, so a deleted repository takes the rows
# along.
class WebhookDelivery < ApplicationRecord
  belongs_to :repository, class_name: 'ProjectRepository'

  # Inserts the delivery unless the index already holds it (ON CONFLICT DO NOTHING, one
  # statement, no exception for the duplicate). Returns the id of the new row, or nil
  # when this delivery was recorded before.
  def self.record_first(repository:, delivery_id:, event:)
    insert({ repository_id: repository.id, delivery_id: delivery_id, event: event, received_at: Time.current },
           unique_by: %i[repository_id delivery_id], returning: %i[id]).rows.first&.first
  end
end
