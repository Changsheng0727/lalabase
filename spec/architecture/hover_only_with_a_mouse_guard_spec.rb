# frozen_string_literal: true

require 'rails_helper'
require 'crass'

# What:  A hover style applies only where a pointer can hover, under the one media query
#        (hover: hover) and (pointer: fine): in Tailwind (`hover:`, `group-hover:`, ...)
#        and in every stylesheet. What a mouse finds by hovering is hidden only under the
#        same query (`can-hover:opacity-0`), so a touch screen shows it from the start.
# Type:  Static guard, without an allowlist. Three tripwires, not a proof.
# Why:   A finger has no hover, but a touch browser keeps the element it tapped in :hover
#        until the next tap somewhere else. Tailwind 3 writes `hover:` without a media
#        query, so on a phone or a tablet a tapped row kept its hover tint and read as
#        selected, and so did 79 rules of the stylesheets (until 2026-12-07). The actions
#        of a time booking (opacity-0 until group-hover) showed only after a tap on their
#        row; behind the query alone they would never have shown at all.
#        The browser half: spec/system/hover_on_touch_screens_spec.rb.
#
# What passes, and has to be caught by the person who reads the diff:
#   * a class list put together at run time, or spread over several strings;
#   * a stylesheet that hides something outside the query and shows it on :hover inside
#     it (the hiding rule names no :hover; hide inside the query, as hover_reveal.css does);
#   * a hover handled in a script (mouseenter, mouseover).
module HoverOnlyWithAMouseGuard
  QUERY = '(hover: hover) and (pointer: fine)'

  STYLESHEETS = 'app/assets/stylesheets'

  # Word-for-word mirrors of the website's stylesheets, held by auth_styles_guard_spec.rb:
  # a change here would be a change there first. Bootstrap Icons is vendored.
  NOT_READ = {
    'auth.css' => 'mirror of the website (auth_styles_guard_spec.rb)',
    'lp_base.css' => 'mirror of the website (auth_styles_guard_spec.rb)',
    'landing_tokens.css' => 'mirror of the website (auth_styles_guard_spec.rb)',
    'bootstrap-icons/' => 'vendored icon font'
  }.freeze

  # The property families a class list can hide and show: the value that hides, and the
  # values that show.
  FAMILIES = {
    opacity: [%w[opacity-0], %w[opacity-100]],
    visibility: [%w[invisible], %w[visible]],
    display: [%w[hidden], %w[block flex inline-flex inline-block grid table-cell]]
  }.freeze

  HOVER_VARIANT = %r{\A(?:(?:group|peer)(?:/[\w-]+)?-)?hover\z}
  QUOTES = %(\"'`)

  module_function

  # Spaces do not count: (hover:hover) is the query as well.
  def normalized(prelude) = prelude.to_s.downcase.gsub(/\s+/, '')

  # `.a:not(:hover)` styles the element while it is NOT hovered: that is its rest, not
  # a hover style.
  def hovering?(selector)
    text = selector.dup
    nil while text.gsub!(/:not\([^()]*\)/, '')
    text.include?(':hover')
  end

  # [selector, media preludes around it] for every style rule, at any depth of @layer
  # and @media.
  def rules(css, preludes = [])
    Crass.parse(css).flat_map do |node|
      case node[:node]
      when :style_rule then [[node[:selector][:value].squish, preludes]]
      when :at_rule
        next [] unless node[:block]

        inner = Crass::Parser.stringify(node[:block])
        media = node[:name].casecmp?('media') ? [normalized(Crass::Parser.stringify(node[:prelude]))] : []
        rules(inner, preludes + media)
      else []
      end
    end
  end

  def hover_outside_query(path, css)
    rules(css).filter_map do |selector, preludes|
      next unless hovering?(selector)
      next if preludes.any? { _1.include?(normalized(QUERY)) }

      "#{path}: #{selector}"
    end
  end

  def read?(path)
    relative = path.delete_prefix("#{STYLESHEETS}/")
    NOT_READ.keys.none? { |name| name.end_with?('/') ? relative.start_with?(name) : relative == name }
  end

  def stylesheets
    Dir.chdir(Rails.root) { Dir["#{STYLESHEETS}/**/*.css"] }.select { read?(_1) }.sort
  end

  def variants_and_utility(token)
    parts = token.split(':')
    [parts[0...-1], parts.last.delete_prefix('!')]
  end

  # The class list around one position of a line: from the quote before it to the
  # quote after it.
  def list_around(line, offset)
    start = line.rindex(/[#{QUOTES}]/o, offset) || -1
    stop = line.index(/[#{QUOTES}]/o, offset) || line.length
    line[(start + 1)...stop].split
  end

  def hidden_until_hover?(tokens)
    FAMILIES.values.any? do |hides, shows|
      revealed = tokens.any? do |token|
        variants, utility = variants_and_utility(token)
        shows.include?(utility) && variants.any? { _1.match?(HOVER_VARIANT) }
      end
      hidden = tokens.any? do |token|
        variants, utility = variants_and_utility(token)
        hides.include?(utility) && variants.exclude?('can-hover') && variants.none? { _1.match?(HOVER_VARIANT) }
      end
      revealed && hidden
    end
  end

  def hidden_until_hover(path, text)
    text.each_line.with_index(1).flat_map do |line, number|
      line.to_enum(:scan, /hover:/).filter_map do
        tokens = list_around(line, Regexp.last_match.begin(0))
        "#{path}:#{number}: #{tokens.join(' ')}" if hidden_until_hover?(tokens)
      end.uniq
    end
  end

  def markup_files
    Dir.chdir(Rails.root) { Dir['app/{views,components,helpers,javascript}/**/*.{erb,rb,js}'] }.sort
  end
end

RSpec.describe 'Hover only with a mouse guard' do
  let(:guard) { HoverOnlyWithAMouseGuard }

  describe 'Tailwind' do
    let(:config) { Rails.root.join('config/tailwind.config.js').read }

    it 'writes every hover: variant under the query' do
      expect(config).to match(/future:\s*\{[^}]*hoverOnlyWhenSupported:\s*true/m)
    end

    it 'has the can-hover variant, under the same query' do
      expect(config).to include("addVariant('can-hover', '@media #{guard::QUERY}')")
    end
  end

  describe 'a stylesheet' do
    it 'finds a hover rule outside the query, at any depth' do
      css = <<~CSS
        .a:hover { color: red; }
        @layer components { .b:hover .c { color: red; } }
        @media (min-width: 1024px) { .d:hover { color: red; } }
        .e:is(:hover, :focus-visible) td { color: red; }
        .f:hover, .f:focus-visible { color: red; }
        @media (hover: none) { .g:hover { color: red; } }
      CSS

      expect(guard.hover_outside_query('x.css', css).size).to eq(6)
    end

    it 'takes a hover rule inside the query, alone or with another condition' do
      css = <<~CSS
        @media (hover: hover) and (pointer: fine) { .a:hover { color: red; } }
        @layer components { @media (hover:hover)   and (pointer:fine) { .b:hover { color: red; } } }
        @media (min-width: 1024px) and (hover: hover) and (pointer: fine) { .c:hover { color: red; } }
        @media (prefers-reduced-motion: reduce) { @media (hover: hover) and (pointer: fine) { .d:hover { x: y; } } }
      CSS

      expect(guard.hover_outside_query('x.css', css)).to be_empty
    end

    it 'leaves a rule alone that styles the rest of an element (:not(:hover))' do
      expect(guard.hover_outside_query('x.css', '.a:not(:hover), .b:not(:hover):not(.c) { color: red; }')).to be_empty
    end

    it 'reads every stylesheet but the mirrors and the vendored font, and every exception still exists' do
      expect(guard.stylesheets).to include("#{guard::STYLESHEETS}/layout.css", "#{guard::STYLESHEETS}/components/hover_reveal.css")
      expect(guard.stylesheets.grep(/auth\.css|lp_base|landing_tokens|bootstrap-icons/)).to be_empty
      guard::NOT_READ.each_key { |name| expect(Rails.root.join(guard::STYLESHEETS, name)).to exist }
    end

    it 'puts every hover style of the application under the query' do
      found = guard.stylesheets.flat_map { |path| guard.hover_outside_query(path, Rails.root.join(path).read) }

      expect(found).to be_empty, <<~MESSAGE
        A hover style outside @media #{guard::QUERY}. On a touch screen the element a
        finger tapped keeps :hover, and the style stays on it. Put the rule inside the
        query; a selector list that also names :focus-visible or a state class is split,
        the hover half inside, the rest outside:

        #{found.join("\n")}
      MESSAGE
    end
  end

  describe 'a class list' do
    it 'finds what a mouse finds by hovering and a finger never sees' do
      expect(guard.hidden_until_hover?(%w[opacity-0 group-hover:opacity-100])).to be(true)
      expect(guard.hidden_until_hover?(%w[flex opacity-0 transition-opacity group/row-hover:opacity-100])).to be(true)
      expect(guard.hidden_until_hover?(%w[invisible peer-hover:visible])).to be(true)
      expect(guard.hidden_until_hover?(%w[hidden group-hover:flex])).to be(true)
      expect(guard.hidden_until_hover?(%w[lg:opacity-0 hover:opacity-100])).to be(true)
    end

    it 'takes a list that hides only where a mouse can show it, or only dims' do
      expect(guard.hidden_until_hover?(%w[can-hover:opacity-0 group-hover:opacity-100 focus-within:opacity-100])).to be(false)
      expect(guard.hidden_until_hover?(%w[opacity-50 hover:opacity-100])).to be(false)
      expect(guard.hidden_until_hover?(%w[hidden sm:block can-hover:opacity-0 group-hover:opacity-100])).to be(false)
      expect(guard.hidden_until_hover?(%w[opacity-0 focus:opacity-100])).to be(false)
    end

    it 'reads the list around each hover:, from quote to quote' do
      line = %(<p>Don't</p><div class="opacity-0 group-hover:opacity-100"><span class='opacity-0'>)

      expect(guard.hidden_until_hover('x.erb', line)).to eq(['x.erb:1: opacity-0 group-hover:opacity-100'])
    end

    it 'shows nothing of the application only to a mouse' do
      found = guard.markup_files.flat_map { |path| guard.hidden_until_hover(path, Rails.root.join(path).read.scrub) }

      expect(found).to be_empty, <<~MESSAGE
        Hidden until hover, so hidden for good on a touch screen. Hide it only where a
        mouse can show it (can-hover:opacity-0) and show it to the keyboard as well
        (focus-within:opacity-100):

        #{found.join("\n")}
      MESSAGE
    end
  end
end
