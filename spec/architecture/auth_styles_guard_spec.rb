# frozen_string_literal: true

require 'rails_helper'

# The sign-in pages (app/views/devise, layout application_auth) look like the public
# pages of lalabase-website since 05.11.2026: "brutalism light", the guide of that
# repository (doc/design/DESIGN.md there). landing_tokens.css and lp_base.css are
# word-for-word mirrors of the website's, auth.css is the website's plus an appendix for
# the pieces only these pages have.
#
# The rules below are the ones of that guide a stylesheet can break without anybody
# noticing in a diff, the same checks the website runs on its copies: a soft shadow on a
# new box, a gradient, light text on a lime ground (white on #BEF264 measures 1.3:1), a
# hard shadow on something that is not where the eye should go first, and the signal
# orange the old pages used as a second accent.
module AuthStyles
  STYLESHEETS = Rails.root.join('app/assets/stylesheets')
  FILES = %w[auth.css lp_base.css landing_tokens.css].map { |name| STYLESHEETS.join(name) }.freeze

  LIGHT_TEXT = /color:\s*(var\(--lp-white\)|var\(--lp-on-dark(-2)?\)|#fff\b|#ffffff\b|white\b)/i
  LIME_GROUND = /background(-color)?:\s*var\(--lp-accent\)/

  # At rest a hard shadow stands only where the eye should go first: the primary door,
  # the drawn window of the product, the one highlighted term. A selector for a state
  # (hover, press, focus, an error) may throw one anyway.
  SHADOW_AT_REST = [/\.lp-btn--(primary|dark)\b/, /\.lp-auth-win\b/, /\.lp-mark\b/].freeze
  STATE = /:(hover|active|focus|focus-visible|focus-within)\b|aria-pressed="true"|\.is-open\b|--error\b/

  # The faces the tokens name come from lalabase-fonts.css, which the auth layout loads.
  FONTS = STYLESHEETS.join('lalabase-fonts.css')
end

RSpec.describe 'Sign-in page stylesheets follow the website guide', type: :model do
  # Every rule block of every file, as "file: selector" => declarations, comments removed.
  def rules
    AuthStyles::FILES.flat_map do |path|
      css = path.read.gsub(%r{/\*.*?\*/}m, '')
      css.scan(/([^{}]+)\{([^{}]*)\}/).map do |selector, body|
        ["#{path.basename}: #{selector.strip.gsub(/\s+/, ' ')}", body]
      end
    end
  end

  def shadows
    rules.flat_map { |name, body| body.scan(/box-shadow:\s*([^;]+);/).flatten.map { [name, _1.strip] } }
  end

  # A shadow's third length is its blur; tokens (var(...)) are checked where defined.
  def blurred?(value)
    return false if value.start_with?('none', 'var(')

    value.split(/,(?![^(]*\))/).any? do |shadow|
      lengths = shadow.scan(/-?\d*\.?\d+(?:px|em|rem)?(?=\s|$)/)
      lengths.size >= 3 && lengths[2].to_f.positive?
    end
  end

  # An offset shadow: tokens count; a focus ring (0 0 0 3px) or a flat press does not.
  def offset?(value)
    return false if value.start_with?('none')
    return true if value.start_with?('var(')

    value.split(/,(?![^(]*\))/).any? do |shadow|
      shadow.scan(/-?\d*\.?\d+(?:px)?(?=\s|$)/).first(2).any? { |length| length.to_f.nonzero? }
    end
  end

  def shadow_allowed?(selector)
    selector.match?(AuthStyles::STATE) || AuthStyles::SHADOW_AT_REST.any? { selector.match?(_1) }
  end

  it 'reads rules at all' do
    # Without this every guard below passes the day a file moves.
    expect(rules.size).to be > 100
  end

  it 'draws every shadow hard, without blur' do
    soft = shadows.select { |_, value| blurred?(value) }.map { |name, value| "#{name}: #{value}" }

    expect(soft).to be_empty, "Soft shadows:\n#{soft.join("\n")}"
  end

  it 'throws a shadow at rest only where the eye should go first' do
    offenders = shadows.select { |_, value| offset?(value) }.flat_map do |name, value|
      file, selectors = name.split(': ', 2)
      selectors.split(',').map(&:strip).reject { shadow_allowed?(_1) }.map { "#{file}: #{_1} (#{value})" }
    end

    expect(offenders).to be_empty, "Shadows at rest outside the list:\n#{offenders.join("\n")}"
  end

  it 'uses no gradient' do
    expect(rules.filter_map { |name, body| name if body.include?('gradient(') }).to be_empty
  end

  it 'never sets light text on the lime ground' do
    offenders = rules.filter_map do |name, body|
      name if body.match?(AuthStyles::LIME_GROUND) && body.match?(AuthStyles::LIGHT_TEXT)
    end

    expect(offenders).to be_empty, "Light text on lime:\n#{offenders.join("\n")}"
  end

  # The alert flash drew its bar in var(--lp-signal) until 05.11.2026; the token is gone
  # with the second accent, and a var() of an undefined token draws nothing at all.
  it 'brings back no second accent' do
    css = AuthStyles::FILES.map(&:read).join("\n")

    expect(css).not_to match(/#E4552B/i)
    expect(css).not_to include('--lp-signal')
  end

  # Until 22.11.2026 the website's sign-up set its heading in Geist and this sign-in in
  # Archivo, one click apart. The heading face is the website's, and every face a token
  # names is one the instance serves: a family without @font-face falls back to
  # system-ui without a word.
  describe 'faces' do
    def token(name)
      AuthStyles::STYLESHEETS.join('landing_tokens.css').read[/--lp-font-#{name}:\s*'([^']+)'/, 1]
    end

    def served
      AuthStyles::FONTS.read.scan(/@font-face\s*\{([^}]*)\}/).flatten.map do |body|
        [body[/font-family:\s*'([^']+)'/, 1], body[%r{url\('(/fonts/[^']+)'\)}, 1]]
      end
    end

    it 'sets the headings in Geist, as the website does' do
      expect(token('display')).to eq('Geist')
    end

    it 'serves every face a token names, from a file in the repository' do
      families = %w[display body mono brand].map { token(_1) }
      expect(families).to all(be_present)

      families.uniq.each do |family|
        files = served.filter_map { |name, url| url if name == family }
        expect(files).not_to be_empty, "No @font-face for #{family} in lalabase-fonts.css"
        files.each { |url| expect(Rails.public_path.join(url.delete_prefix('/'))).to exist }
      end
    end
  end
end

# The sign-in pages load the app's stylesheet as well (application.css), and its rules for
# a focused field outrank the website's: layout.css draws the edge in cream-500 and takes
# the shadow away, application.css takes the outline away. On the turquoise ground of
# 08.12.2026 that edge measured 2.9:1, under the 3:1 a control's edge needs (WCAG 1.4.11).
# Which rule wins is a question of the cascade across files, so a browser answers it.
RSpec.describe 'Sign-in page controls in focus', type: :system do
  let(:controls) { ['input[type=email]', 'input[type=password]', 'input[type=checkbox]'] }

  def style(selector, property)
    page.evaluate_script(
      "getComputedStyle(document.querySelector(#{selector.to_json})).getPropertyValue(#{property.to_json})"
    )
  end

  def look(selector)
    %w[border-top-color box-shadow outline-style].map { style(selector, _1) }
  end

  def channels(color)
    color.scan(/\d+(?:\.\d+)?/).map(&:to_f)
  end

  def luminance(rgb)
    linear = rgb.map do |channel|
      value = channel / 255
      value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055)**2.4
    end
    linear.zip([0.2126, 0.7152, 0.0722]).sum { |value, weight| value * weight }
  end

  # The edge as it shows over the ground: a transparent edge is the ground, no edge at all.
  def contrast(edge, ground)
    values = channels(edge)
    rgb = values.first(3)
    alpha = values.fetch(3, 1.0)
    under = channels(ground).first(3)
    shown = rgb.zip(under).map { |top, bottom| (top * alpha) + (bottom * (1 - alpha)) }
    light, dark = [luminance(shown), luminance(under)].minmax.reverse
    (light + 0.05) / (dark + 0.05)
  end

  # Focus as a keyboard gives it, so :focus-visible applies as it would for a reader.
  def focus(selector)
    page.execute_script("document.querySelector(#{selector.to_json}).focus()")
    page.driver.browser.action.send_keys(:shift).perform
    settled
  end

  # A field eases its shadow in and out (120 ms): read it once that has ended.
  def settled
    page.document.synchronize do
      moving = page.evaluate_script(
        "[...document.querySelectorAll('.lp-input, .lp-checkbox')].some(control => control.getAnimations().length)"
      )
      raise Capybara::ExpectationNotMet, 'still easing' if moving
    end
  end

  it 'draws a focused control with an edge of 3:1 on the ground, and unlike one at rest' do
    visit new_user_session_path
    ground = style('.lp-auth-form-col', 'background-color')
    # "Remember me" comes checked, and a checked box is filled, not edged: measure it unchecked.
    page.execute_script("document.activeElement.blur(); document.querySelector('input[type=checkbox]').checked = false")
    settled
    at_rest = controls.index_with { look(_1) }

    aggregate_failures do
      controls.each do |control|
        focus(control)
        edge = style(control, 'border-top-color')

        expect(contrast(edge, ground)).to be >= 3.0, "#{control}: edge #{edge} on #{ground}"
        expect(look(control)).not_to eq(at_rest[control]), "#{control}: focus looks like rest"
      end
    end
  end
end
