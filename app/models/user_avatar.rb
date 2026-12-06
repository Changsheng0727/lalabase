# frozen_string_literal: true

# The ONE owner of every number and list that governs the profile picture
# (doc/user_display_name_avatar_plan.md, S2) — read by the User validation,
# the profile form (accept attribute, hint text with interpolated size), the
# error messages and the variant declaration. Same single-owner idea as
# RichTextEmbeds: a second literal of any of these is drift between browser,
# server and message text. The pixel ceiling the crop asks is not the profile
# picture's own: MediaLimits::MAX_PIXELS.
module UserAvatar
  # User decision 2026-09-04: PNG/JPEG/WebP, max 2 MB. Product rule, not a
  # security boundary — Rails identifies the real type on attach and SVG is
  # never on the list.
  CONTENT_TYPES = %w[image/png image/jpeg image/webp].freeze

  MAX_BYTE_SIZE = 2.megabytes

  # resize_to_fill for the :thumb variant — crisp at the 32px circle on
  # retina displays.
  THUMB_SIZE = [96, 96].freeze

  def self.max_megabytes = MAX_BYTE_SIZE / 1.megabyte

  # Value for the file field's `accept` attribute.
  def self.accept = CONTENT_TYPES.join(',')
end
