# frozen_string_literal: true

require 'ffi'

module MediaLimits
  # libvips exposes the visible HEIF canvas. libheif decodes the original
  # canvas before applying the crop, and exposes its dimensions on the handle.
  module HeifHeader
    module Native
      extend FFI::Library

      class Error < FFI::Struct
        layout :code, :int, :subcode, :int, :message, :pointer
      end

      begin
        ffi_lib ['libheif.so.1', 'libheif.1.dylib', 'heif']
        attach_function :heif_context_alloc, [], :pointer
        attach_function :heif_context_free, [:pointer], :void
        attach_function :heif_context_read_from_file, %i[pointer string pointer], Error.by_value
        attach_function :heif_context_get_list_of_top_level_image_IDs, %i[pointer pointer int], :int
        attach_function :heif_context_get_image_handle, %i[pointer uint32 pointer], Error.by_value
        attach_function :heif_image_handle_release, [:pointer], :void
        attach_function :heif_image_handle_get_ispe_width, [:pointer], :int
        attach_function :heif_image_handle_get_ispe_height, [:pointer], :int
        AVAILABLE = true
      rescue LoadError
        AVAILABLE = false
      end
    end
    private_constant :Native

    def self.measure(path, visible)
      raise Refused.new(reason: UNREADABLE) unless Native::AVAILABLE

      context = Native.heif_context_alloc
      raise Refused.new(reason: UNREADABLE) if context.null?

      result = Native.heif_context_read_from_file(context, path.to_s, nil)
      raise Refused.new(reason: UNREADABLE) unless result[:code].zero?

      # Use the first top-level item (Active Storage's page zero).
      id = FFI::MemoryPointer.new(:uint32)
      count = Native.heif_context_get_list_of_top_level_image_IDs(context, id, 1)
      raise Refused.new(reason: UNREADABLE) unless count == 1

      slot = FFI::MemoryPointer.new(:pointer)
      result = Native.heif_context_get_image_handle(context, id.read_uint32, slot)
      raise Refused.new(reason: UNREADABLE) unless result[:code].zero?

      handle = slot.read_pointer
      raise Refused.new(reason: UNREADABLE) if handle.null?

      width = Native.heif_image_handle_get_ispe_width(handle)
      height = Native.heif_image_handle_get_ispe_height(handle)
      raise Refused.new(reason: UNREADABLE) unless width.positive? && height.positive?

      source = visible.with(width: width, height: height)
      source.pixels >= visible.pixels ? source : visible
    ensure
      Native.heif_image_handle_release(handle) if handle && !handle.null?
      Native.heif_context_free(context) if context && !context.null?
    end
  end
end
