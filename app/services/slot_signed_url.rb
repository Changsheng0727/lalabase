# frozen_string_literal: true

# The signed download address of a stored file, the same string for every call
# within one slot of time. For a list that names a file's address per row and is
# asked again and again: GET /api/v1/tickets/:id/attachments.
#
# `blob.url(expires_in:)` stamps the expiry with the millisecond of the call, so
# the same file has another address in every answer. A client that keeps what it
# loaded by address then never finds it again and loads every file once more per
# call, each download a request to this application on the Disk service
# (production's) and counted in Rack::Attack's requests/ip. That is the avatar
# incident of 2026-09-07 (CLAUDE.md, "Signed Active Storage URLs in Lists"), and
# the rule here is the avatar's (Neo::Users::AvatarComponent#picture_url_expires_at):
#
#   slots of `lifetime` count from the epoch; an address signed in a slot expires
#   at the end of the NEXT slot
#
# So an address opens its file for at least `lifetime` and at most twice that,
# and never dies before a request for it can leave the client.
#
#   expires_at = SlotSignedUrl.expires_at(lifetime: 5.minutes)   # once per answer
#   SlotSignedUrl.call(blob: blob, expires_at: expires_at)       # once per row
#
# Rails gives the Disk service no way to sign for a moment instead of a span
# (DiskService#generate_url takes expires_in only), so the Disk address is signed
# here, with the payload, the purpose and the route of the gem. The spec holds the
# two against each other at one frozen moment: a gem that signs differently one
# day fails there. Another service signs its own address for the rest of the span:
# its downloads do not pass this application.
#
# Entry point: call
class SlotSignedUrl
  # @return [Time] the end of the slot after the one `now` lies in, in UTC
  def self.expires_at(lifetime:, now: Time.current)
    slot = lifetime.to_i
    raise ArgumentError, 'lifetime must be at least a second' unless slot.positive?

    Time.at(now.to_i - (now.to_i % slot) + (2 * slot)).utc
  end

  # @param blob [ActiveStorage::Blob]
  # @param expires_at [Time] from .expires_at
  # @return [String] an address that needs no session
  def self.call(blob:, expires_at:) = new(blob: blob, expires_at: expires_at).call

  def initialize(blob:, expires_at:)
    @blob = blob
    @expires_at = expires_at
  end

  def call
    return disk_url if disk_service?

    @blob.url(expires_in: [@expires_at - Time.current, 1].max)
  end

  private

  # Rails loads the class of a service only where that service is configured.
  def disk_service?
    defined?(ActiveStorage::Service::DiskService) && @blob.service.is_a?(ActiveStorage::Service::DiskService)
  end

  # What Blob#url and DiskService#generate_url build, with expires_at in place of
  # expires_in.
  def disk_url
    options = ActiveStorage::Current.url_options
    raise ArgumentError, 'ActiveStorage::Current.url_options is not set' if options.blank?

    Rails.application.routes.url_helpers.rails_disk_service_url(signed_key, filename: @blob.filename, **options)
  end

  def signed_key
    ActiveStorage.verifier.generate(
      { key: @blob.key, disposition: content_disposition, content_type: @blob.content_type_for_serving,
        service_name: @blob.service.name },
      expires_at: @expires_at, purpose: :blob_key
    )
  end

  # Inline, unless Rails serves this content type as a download only.
  def content_disposition
    type = @blob.forced_disposition_for_serving.to_s.presence_in(%w[attachment inline]) || 'inline'
    ActionDispatch::Http::ContentDisposition.format(disposition: type, filename: @blob.filename.sanitized)
  end
end
