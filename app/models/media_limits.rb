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
  # compresses just as hard.
  #
  # Decision 2026-12-06: 64 MP, where 50 MP stood before. A phone camera with
  # a 50 MP sensor writes up to 8192x6144, which is 50.3 million pixels: the
  # old number stood just below a picture people take, and a panorama lies
  # above it. 64 MP leaves room over both. As 8-bit RGBA an image at the
  # ceiling is 256 MB of pixels; the SVG above declares nine times that.
  # Read by UserAvatars::CropUpload before it crops an upload.
  MAX_PIXELS = 64_000_000
end
