# frozen_string_literal: true

require 'rails_helper'

# What:  The pixel ceiling for an image handed to libvips has ONE owner,
#        MediaLimits (app/models/media_limits.rb). No other file under app/, lib/ or
#        config/ defines a constant that carries PIXEL in its name, and none spells the
#        number of the ceiling out. The number itself is held to its two reasons: it
#        takes the frame of a 50 MP phone sensor and refuses the canvas of an SVG bomb.
# Type:  Static guard without an allow list. A tripwire, not a proof.
# Why:   Until 2026-12-06 the number stood in UserAvatar, beside the rules of the profile
#        picture, and its one reader was the avatar crop. A ceiling on what a decode may
#        cost is not a rule of one feature: the next reader would have reached into the
#        avatar's module for it, or written the number a second time. Two numbers are two
#        limits, and the looser one is the limit.
#
# How:   every .rb, .rake, .erb and .js file under app/, lib/ and config/ is read line by
#        line. A line that assigns a constant with PIXEL in its name counts (Ruby, and a
#        `const` of a script), and so does a line that holds the digits of
#        MediaLimits::MAX_PIXELS as a number of its own, with or without underscores. The
#        digits are read from the owner, so the guard follows a changed ceiling. The
#        number counts in a comment as well: a comment says it in megapixels.
#
# Not seen (the person who reads the diff):
#   * a second ceiling under another name (`MAX_AREA = 40_000_000`) or as another number;
#   * the number put together (`64 * 1_000_000`, `6.4e7`) or read from the environment;
#   * a limit on one side (`width > 10_000`), which is another rule and may be one;
#   * a file outside the three directories, and a template or stylesheet in a pixel unit:
#     `px` is a length on a page, not a canvas.
module MediaLimitsSingleOwnerGuard
  OWNER = 'app/models/media_limits.rb'

  DIRECTORIES = %w[app lib config].freeze
  EXTENSIONS = %w[rb rake erb js].freeze

  # An assignment at the start of a line: `MAX_PIXELS = 1`, `Foo::MAX_PIXELS ||= 1`,
  # `const MAX_PIXELS = 1`, `export const MAX_PIXELS = 1`. Not a comparison, a hash rocket
  # or a match, and not a comment (its line starts with another character).
  PIXEL_CONSTANT = /
    ^\s*
    (?:(?:export\s+)?(?:const|let|var)\s+)?
    (?:[A-Z]\w*::)*
    (?=[A-Z0-9_]*PIXEL)[A-Z][A-Z0-9_]*
    \s*(?:\|\|)?=(?![=~>])
  /x

  module_function

  # The ceiling as it may be typed: its digits, an underscore allowed between any two,
  # and neither a digit nor an underscore on either side (150_000_000 is another number).
  def ceiling_literal(number = MediaLimits::MAX_PIXELS)
    /(?<![\d_])#{number.to_s.chars.join('_?')}(?![\d_])/
  end

  def files
    DIRECTORIES.flat_map { |directory| Rails.root.glob("#{directory}/**/*.{#{EXTENSIONS.join(',')}}") }
               .map { |file| file.relative_path_from(Rails.root).to_s }
               .sort
  end

  # "path:line" for every line of a file outside the owner that the pattern finds.
  def findings(pattern)
    (files - [OWNER]).flat_map do |file|
      Rails.root.join(file).each_line.with_index(1).filter_map do |line, number|
        "#{file}:#{number}" if line.scrub.match?(pattern)
      end
    end
  end
end

RSpec.describe 'The pixel ceiling has one owner' do
  let(:guard) { MediaLimitsSingleOwnerGuard }

  it 'reads the files it promises to read, the owner among them' do
    expect(guard.files).to include(guard::OWNER, 'app/models/user_avatar.rb', 'app/services/user_avatars/crop_upload.rb')
    expect(guard.files.size).to be > 1000
  end

  it 'defines a pixel constant in the owner and nowhere else' do
    advice = "A constant with PIXEL in its name belongs to MediaLimits (#{guard::OWNER}): " \
             'move it there or read the one that stands there.'

    found = guard.findings(guard::PIXEL_CONSTANT)

    expect(Rails.root.join(guard::OWNER).read).to match(guard::PIXEL_CONSTANT)
    expect(found).to be_empty, "#{advice}\n  #{found.join("\n  ")}"
  end

  it 'spells the ceiling out in the owner and nowhere else' do
    advice = 'The number of MediaLimits::MAX_PIXELS stands in another file. ' \
             'Read the constant: a second literal is a second limit.'

    found = guard.findings(guard.ceiling_literal)

    expect(Rails.root.join(guard::OWNER).read).to match(guard.ceiling_literal)
    expect(found).to be_empty, "#{advice}\n  #{found.join("\n  ")}"
  end

  it 'leaves no pixel constant in the modules of the neighbouring rules' do
    [UserAvatar, RichTextEmbeds].each do |owner_of_bytes|
      expect(owner_of_bytes.constants.grep(/PIXEL/)).to be_empty, "#{owner_of_bytes} carries a pixel constant"
    end
    expect(MediaLimits::MAX_PIXELS).to be_a(Integer).and(be_positive)
  end

  # Why the number is what it is (decision 2026-12-06, 50 MP before). A lower ceiling
  # turns the first example red, a far higher one the second.
  describe 'the number' do
    it 'takes the full frame of a 50 MP phone sensor' do
      expect(8192 * 6144).to be <= MediaLimits::MAX_PIXELS
    end

    it 'refuses the canvas a few bytes of SVG declare' do
      expect(24_000 * 24_000).to be > MediaLimits::MAX_PIXELS
    end
  end

  describe 'the patterns' do
    it 'take an assigned pixel constant in Ruby and in a script' do
      [
        '  MAX_PIXELS = 50_000_000',
        'MAX_PIXELS=1',
        '    UserAvatar::MAX_PIXELS ||= 1',
        'THUMB_PIXEL_BUDGET = 4',
        'PIXEL_CEILING = 1',
        'PIXELS = 1',
        'const MAX_PIXELS = 1',
        'export const MAX_PIXELS = 1'
      ].each { |line| expect(line).to match(guard::PIXEL_CONSTANT) }
    end

    it 'leave a reader, a comparison and a comment alone' do
      [
        '  return if image.width * image.height > MediaLimits::MAX_PIXELS',
        '  MAX_PIXELS == 1',
        '  # MAX_PIXELS = 50_000_000',
        '  // const MAX_PIXELS = 1',
        "    # crop: hash-like with 'x', 'y', 'size' in PIXELS of the original image",
        '  MAX_BYTE_SIZE = 2.megabytes',
        '  pixels = width * height'
      ].each { |line| expect(line).not_to match(guard::PIXEL_CONSTANT) }
    end

    it 'take the ceiling however its digits are grouped, and no longer number' do
      pattern = guard.ceiling_literal(50_000_000)

      ['x = 50_000_000', 'x = 50000000', 'limit(5000_0000)', '> 50_000_000 # ceiling'].each do |line|
        expect(line).to match(pattern)
      end
      ['x = 150_000_000', 'x = 50_000_000_0', 'x = 500_000_000', 'x = 5_000_000', 'x = 50_000_001'].each do |line|
        expect(line).not_to match(pattern)
      end
    end
  end
end
