# frozen_string_literal: true

# The ONE owner of the numbers that bound what an image costs to decode. The
# byte limits stay with the rules they belong to (RichTextEmbeds for images in
# rich texts, UserAvatar for the profile picture): how large a file may be is a
# product rule of each feature. How large a canvas may be is not. It is a rule
# of the machine that decodes it, the same for every feature, so it stands
# here once. Same single-owner idea as those two: a second literal of the
# number is two limits that drift apart.
# Guard: spec/architecture/media_limits_single_owner_spec.rb.
module MediaLimits
  # Pixel ceiling (width times height) for an image this application hands to
  # libvips. Bytes alone do not bound the work: 120 bytes of SVG declare
  # 24000x24000 and cost half a gigabyte of RSS, and a flat-colour PNG
  # compresses just as hard. Loose enough for a phone photo (a 24 MP sensor is
  # today's high end), tight enough that a bomb never reaches the decode.
  # Read by UserAvatars::CropUpload before it crops an upload.
  MAX_PIXELS = 50_000_000
end
