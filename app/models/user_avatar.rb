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

  # The :thumb variant of a user's picture when one can be shown, nil otherwise
  # (initials). The one rule for the web's chip (Neo::Users::AvatarComponent) and
  # the picture of the API (Api::V1::PersonRef). user may be nil (a deleted account).
  #
  # respond_to?: Admin::User shares the NameDisplay concern but deliberately has no
  # attachment (user.rb).
  #
  # persisted?: attached? is ALSO true for a pending attachment — the file the user
  # just picked on a form whose save then failed (wrong current password, a picture
  # over the size limit). Its blob is a new record, and signed_id refuses those with
  # ArgumentError, which turns every such re-render into a 500 — including the one
  # that should show the size error. Nothing is stored yet, so the honest answer is
  # no picture.
  def self.thumb(user)
    return unless user.respond_to?(:avatar) && user.avatar.attached?

    blob = user.avatar.blob
    return unless blob&.persisted? && blob.representable?

    user.avatar.variant(:thumb)
  end

  # When a picture's signed address expires: the slot rule of SlotSignedUrl with the
  # lifetime Active Storage signs for (config.active_storage.urls_expire_in, 15
  # minutes), so every address of one picture signed within one slot is the same
  # string. nil when no lifetime is configured: the route then builds the plain,
  # unexpiring address, which is stable already. Why the slot: the avatar incident
  # of 2026-09-07 (CLAUDE.md, "Signed Active Storage URLs in Lists").
  def self.picture_expires_at(now = Time.current)
    lifetime = ActiveStorage.urls_expire_in
    return if lifetime.to_i.zero?

    SlotSignedUrl.expires_at(lifetime: lifetime, now: now)
  end
end
