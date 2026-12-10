# frozen_string_literal: true

# How /api/v1 names a person with an account beside its id: the name and, in an
# answer of REST, the profile picture (API 1.27.0).
#
#   { id:, name:, picture: { url:, version: } }   with a picture
#   { id:, name:, picture: nil }                   without one
#   { id:, name: nil, picture: nil }               an account that is gone (the caller's id stays)
#
# * picture is the :thumb variant (UserAvatar::THUMB_SIZE), the square the web shows.
#   The shape is the client's: the web draws a square, the phone app a circle.
# * url is the signed address of the web's chip (rails_storage_proxy), on the host the
#   request came to. It needs no session and no token. Every address of one picture
#   signed within one slot of ActiveStorage.urls_expire_in is the same string
#   (UserAvatar.picture_expires_at): the avatar incident of 2026-09-07 (CLAUDE.md,
#   "Signed Active Storage URLs in Lists").
# * version stays the same while the picture and the variant stay the same, across
#   slots, so a client that keeps pictures by version loads each one once and not once
#   per slot. A digest of the file's checksum and the variant, never the storage key.
# * nil: no picture, one not stored yet, or one that cannot be shown (UserAvatar.thumb).
#
# Only REST carries pictures. The serializers REST shares with the MCP tools
# (Tickets::Serializer, Notifications::Serializer) take a ref and default to
# .names_only, which builds { id:, name: } as before: a signed address is nothing an
# AI provider can use, and nothing it should hold.
#
# One ref per answer (.with_pictures), so the expiry is reckoned once. A list loads
# the pictures of its people with them (#including, #preload), or every picture costs
# a query (Prosopite).
#
# Entry point: call
module Api
  module V1
    class PersonRef
      # What a list includes for the picture of an account.
      PICTURE = { avatar_attachment: :blob }.freeze
      # Long enough to tell pictures apart, short enough to read in a log.
      VERSION_LENGTH = 24

      def self.names_only = new(pictures: false)

      def self.with_pictures(now: Time.current) = new(pictures: true, now: now)

      def initialize(pictures:, now: Time.current)
        @pictures = pictures
        @expires_at = UserAvatar.picture_expires_at(now) if pictures
      end

      def pictures? = @pictures

      # @param user [User, nil] nil for an account that is gone
      # @param id [String, nil] the id the caller names, the user's by default: a row that
      #   points at an erased account keeps its id
      def call(user, id: user&.id)
        ref = { id: id, name: user&.display_name }
        pictures? ? ref.merge(picture: picture(user)) : ref
      end

      # The picture alone, for a shape that names the person itself (the people
      # directory): { url:, version: } or nil.
      def picture(user)
        thumb = UserAvatar.thumb(user)
        thumb && { url: url(thumb), version: version(thumb) }
      end

      # The association to an account as a relation includes it: with its picture when
      # this answer carries pictures.
      def including(association) = pictures? ? { association => PICTURE } : association

      # Loads the pictures of accounts already read, in one query each for the
      # attachments and the files. Accounts whose picture is loaded cost nothing.
      # Every copy counts: one account read by two queries is two records that compare
      # equal, and a plain uniq would leave the second without its picture (a query each).
      def preload(users)
        return unless pictures?

        records = Array(users).compact.uniq(&:__id__)
        ActiveRecord::Associations::Preloader.new(records: records, associations: PICTURE).call if records.any?
      end

      private

      def url(thumb)
        options = ActiveStorage::Current.url_options
        raise ArgumentError, 'ActiveStorage::Current.url_options is not set' if options.blank?

        Rails.application.routes.url_helpers.rails_storage_proxy_url(thumb, expires_at: @expires_at, **options)
      end

      def version(thumb)
        Digest::SHA256.hexdigest("#{thumb.blob.checksum}:#{thumb.variation.digest}").first(VERSION_LENGTH)
      end
    end
  end
end
