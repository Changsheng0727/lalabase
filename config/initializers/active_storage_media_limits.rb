# frozen_string_literal: true

# Puts the ceilings of MediaLimits (app/models/media_limits.rb) in front of every
# image Active Storage decodes. Three places, each a class of the gem:
#
# * ActiveStorage::Variation#transform is the one place a file is handed to the image
#   library. MediaLimits::DecodeGate measures it there, so the gate holds whichever
#   transformer the engine picks after the initializers ran.
# * #processed of ActiveStorage::VariantWithRecord and ActiveStorage::Variant is what a
#   request and a job call. MediaLimits::RefusalNote remembers a refusal at the blob
#   there.
# * ActiveStorage::Representations::BaseController is the parent of both representation
#   routes. MediaRefusalResponse answers a refusal there with a placeholder picture.
#
# to_prepare, like direct_uploads_guard.rb: the classes of the gem are reloaded in
# development together with our modules, and each has to get them again.
# Guard: spec/config/active_storage_media_limits_spec.rb reads the classes at run time.
Rails.application.config.to_prepare do
  ActiveStorage::Variation.prepend(MediaLimits::DecodeGate) unless ActiveStorage::Variation < MediaLimits::DecodeGate

  [ActiveStorage::VariantWithRecord, ActiveStorage::Variant].each do |variant_class|
    variant_class.prepend(MediaLimits::RefusalNote) unless variant_class < MediaLimits::RefusalNote
  end

  representations = ActiveStorage::Representations::BaseController
  representations.include(MediaRefusalResponse) unless representations < MediaRefusalResponse
end
