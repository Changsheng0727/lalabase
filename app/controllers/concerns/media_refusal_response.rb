# frozen_string_literal: true

# Answers a request for a variant of an image that is not decoded
# (MediaLimits::Refused: over a ceiling, or no readable header) with a redirect
# to a placeholder picture instead of an error page. The request comes from an
# <img> in a page, so the answer has to be a picture; the file itself can still
# be opened and downloaded through its own link, which decodes nothing.
#
# Included into ActiveStorage::Representations::BaseController by
# config/initializers/active_storage_media_limits.rb. The redirect and the
# proxy controller inherit from it and declare no rescue of their own, so both
# routes answer the same way.
#
# The answer is not stored by anybody (no-store): once a ceiling is raised the
# same address serves the picture.
#
# Guard: spec/requests/active_storage/representation_ceiling_spec.rb.
module MediaRefusalResponse
  extend ActiveSupport::Concern

  # A drawing of our own under app/assets/images: 4:3, no text, grey that reads
  # on a light and on a dark page.
  PLACEHOLDER = 'media/preview_unavailable.svg'

  included do
    rescue_from MediaLimits::Refused, with: :lead_to_placeholder
  end

  private

  # allow_other_host: the address comes from the asset pipeline, and an
  # instance may serve its assets from a host of their own.
  def lead_to_placeholder
    no_store
    redirect_to helpers.image_path(PLACEHOLDER), allow_other_host: true
  end
end
