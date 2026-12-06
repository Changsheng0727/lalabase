# frozen_string_literal: true

require 'rails_helper'

# What:  The files of the application that hand an image to an image library themselves
#        are a short list, and each entry says how it is held to the ceilings of
#        MediaLimits. Everything else gets its pictures through Active Storage, where
#        MediaLimits::DecodeGate stands in front of every variant.
# Type:  Static guard with an allow list that only shrinks. A tripwire, not a proof.
# Why:   The gate stands at ActiveStorage::Variation#transform. A service that opens a
#        file with libvips or ImageMagick by itself never passes it, and bytes do not
#        bound what such a decode costs: 1.5 MB of PNG can declare 400 megapixels. A new
#        decode site is a decision (ask MediaLimits first), not a line that slips in
#        beside the others.
#
# How:   every .rb, .rake and .erb file under app/, lib/ and config/ is read line by
#        line, comment lines left out. A line counts when it names a constant of an image
#        library (Vips, ImageProcessing, MiniMagick, Magick) and reaches into it with
#        `::` or `.`. A file with such a line needs an entry in DECODE_SITES; an entry
#        without such a line, or for a file that is gone, is red.
#
# Not seen (the person who reads the diff):
#   * a library reached another way: a constant in a variable, `constantize`, a shell
#     command (`convert`, `vips`, `gs`), a gem that decodes inside itself;
#   * the previewers of Active Storage (PDF and video): they call programs, and their
#     bound is another slice;
#   * script/ and bin/: run by hand over files of the repository, never over an upload;
#   * whether a listed file really asks the ceilings: its own spec holds that.
module ImageDecodeSitesGuard
  DIRECTORIES = %w[app lib config].freeze
  EXTENSIONS = %w[rb rake erb].freeze

  LIBRARY_USE = /(?<![\w:])(?:::)?(?:Vips|ImageProcessing|MiniMagick|Magick)(?:::|\.)\w/

  # file => how the ceilings reach it. Only shrinks.
  DECODE_SITES = {
    'app/models/media_limits.rb' =>
      'The owner: it opens a file to read its header, which is the measurement itself.',
    'app/models/media_limits/decode_gate.rb' =>
      'Translates a native WebP decode error into a refusal after header-only admission.',
    'app/services/user_avatars/crop_upload.rb' =>
      'Crops the upload before it is stored, so no blob and no variant exist yet. It asks ' \
      'MediaLimits.admit! for the image before applying EXIF orientation ' \
      '(spec/services/user_avatars/crop_upload_spec.rb, "the pixel ceiling").',
    'app/services/bmp_attachment_conversion.rb' =>
      'A one-time conversion run by hand from a rake task, over BMP files only. ' \
      'It leaves with that task.'
  }.freeze

  module_function

  def files
    DIRECTORIES.flat_map { |directory| Rails.root.glob("#{directory}/**/*.{#{EXTENSIONS.join(',')}}") }
               .map { |file| file.relative_path_from(Rails.root).to_s }
               .sort
  end

  def comment?(line)
    line.match?(/\A\s*(?:#|<%#)/)
  end

  # "path:line" for every line of a file that reaches into an image library.
  def findings(file)
    Rails.root.join(file).each_line.with_index(1).filter_map do |line, number|
      text = line.scrub
      "#{file}:#{number}" if !comment?(text) && text.match?(LIBRARY_USE)
    end
  end

  def sites
    files.index_with { |file| findings(file) }.reject { |_, found| found.empty? }
  end
end

RSpec.describe 'Image libraries are called from a short list of files' do
  let(:guard) { ImageDecodeSitesGuard }
  let(:sites) { guard.sites }

  it 'reads the files it promises to read' do
    expect(guard.files).to include(*guard::DECODE_SITES.keys.select { |file| Rails.root.join(file).exist? })
    expect(guard.files.size).to be > 1000
  end

  it 'finds no call into an image library outside the list' do
    unlisted = sites.except(*guard::DECODE_SITES.keys)
    advice = 'A file calls an image library itself. Let Active Storage make the picture (a variant passes ' \
             'MediaLimits::DecodeGate), or ask MediaLimits.admit! of the file first and add the file to ' \
             'DECODE_SITES with the way the ceilings reach it.'

    expect(unlisted).to be_empty, "#{advice}\n  #{unlisted.values.flatten.join("\n  ")}"
  end

  it 'keeps no entry for a file that is gone or calls no library any more' do
    stale = guard::DECODE_SITES.keys.reject { |file| sites.key?(file) }

    expect(stale).to be_empty, "DECODE_SITES only shrinks: remove #{stale.join(', ')}"
  end

  it 'gives every entry a reason' do
    expect(guard::DECODE_SITES.values).to all(be_a(String).and(match(/\S.{30,}/)))
  end

  describe 'the pattern' do
    it 'takes a call into each library' do
      [
        '  image = Vips::Image.new_from_file(path)',
        '  ::Vips::Image.new_from_buffer(data, "")',
        '  ImageProcessing::Vips.source(file).resize_to_limit(10, 10).call',
        '  ImageProcessing::MiniMagick.source(file)',
        '  image = MiniMagick::Image.read(data)',
        '  Magick::Image.read(path)',
        '  Vips.cache_set_max(0)',
        '<%= Vips::Image.new_from_file(path).width %>',
        'rescue Vips::Error'
      ].each { |line| expect(line).to match(guard::LIBRARY_USE), line }
    end

    it 'leaves our own names and a word in a sentence alone' do
      [
        '  ActiveStorage::VIPS_AVAILABLE',
        '  MediaLimits.admit!(path)',
        '  config.active_storage.variant_processor = :vips',
        "  require 'active_storage/vips'",
        '  ActiveStorage::Analyzer::ImageAnalyzer::Vips',
        '  Neo::ImageProcessingNote.new',
        '  MyVips::Thing.call',
        "  logger.info('Vips is missing')"
      ].each { |line| expect(line).not_to match(guard::LIBRARY_USE), line }
    end

    it 'reads a comment as a comment' do
      ['  # Vips::Image.new_from_file(path)', '<%# Vips::Image %>'].each do |line|
        expect(guard.comment?(line)).to be(true)
      end
      expect(guard.comment?('  image = Vips::Image.black(1, 1) # a square')).to be(false)
    end
  end
end
