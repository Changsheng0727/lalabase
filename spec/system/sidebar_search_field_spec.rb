# frozen_string_literal: true

require 'rails_helper'

# What: the search field on top of the sidebar inside an organisation, measured on the real
#       element in a browser with CSS: surface, edge, radius, height, the magnifier in the line
#       of the row icons, the gap to the row below, the type sizes, hover and keyboard focus;
#       in the light, the dark and the pop theme; and the shortcut label of the platform.
# Why:  the field is a button drawn like an input. What makes it read as a field (and not as
#       a second open row, which is the white tile of the same sidebar) is only visible in a
#       browser. The numbers are printed (MEASURE lines) for the record of a run.
RSpec.describe 'The search field of the sidebar (System)', type: :system do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user, language_preference: 'de') }

  before do
    # CSS on: the look is what this spec measures.
    driven_by :selenium_chrome_headless_full
    Prosopite.pause
    ActsAsTenant.with_tenant(organisation) do
      create(:project, organisation: organisation)
      create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation),
                          active: true)
    end
    ActsAsTenant.current_tenant = nil
    login_as(user, scope: :user)
    page.driver.browser.manage.window.resize_to(1280, 900)
  end

  after { Prosopite.resume }

  def field_css = '#global-search-nav button'

  def open_notifications(theme: 'light')
    visit organisation_notifications_path(organisation, state_filters: %w[read unread])
    page.execute_script("window.__lbTheme.set('#{theme}')")
    expect(page).to have_css(field_css)
    # The rows and the sidebar ease their colours (transition-colors, transition-all): a colour
    # read right after the switch is a frame of the old theme. Wait until the open row stands in
    # this theme's white and no transition runs in the sidebar.
    wait_for("the open row in the #{theme} theme") { style(open_row_css, 'backgroundColor') == token('white') }
    wait_for('the sidebar at rest') { sidebar_at_rest? }
  end

  def sidebar_at_rest?
    page.evaluate_script(<<~JS)
      document.querySelector('#sidebar').getAnimations({ subtree: true })
        .filter((animation) => animation instanceof CSSTransition && animation.playState === 'running').length === 0
    JS
  end

  def style(selector, property)
    page.evaluate_script("getComputedStyle(document.querySelector('#{selector}'))['#{property}']")
  end

  # A token of the theme that is on now, as the browser writes a colour.
  def token(name)
    triple = page.evaluate_script("getComputedStyle(document.documentElement).getPropertyValue('--#{name}')").split
    "rgb(#{triple.join(', ')})"
  end

  def box(selector)
    page.evaluate_script(<<~JS, selector).transform_keys(&:to_sym)
      (() => {
        const r = document.querySelector(arguments[0]).getBoundingClientRect()
        return { top: r.top, bottom: r.bottom, left: r.left, right: r.right, height: r.height }
      })()
    JS
  end

  # The row right below the field (its link or button) and that row's icon.
  def row_below_css = '#global-search-nav + li > .sidebar-row'
  def row_below_icon_css = '#global-search-nav + li > .sidebar-row > i'
  def open_row_css = '#sidebar .sidebar-row--active'

  def linear(channel)
    c = channel / 255
    c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055)**2.4
  end

  def luminance(rgb)
    channels = rgb.scan(/\d+(?:\.\d+)?/).first(3).map { |channel| linear(channel.to_f) }
    channels.zip([0.2126, 0.7152, 0.0722]).sum { |c, w| c * w }
  end

  def contrast(one, other)
    light, dark = [luminance(one), luminance(other)].minmax.reverse
    (light + 0.05) / (dark + 0.05)
  end

  def visible_key
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll('#{field_css} kbd'))
        .filter((key) => getComputedStyle(key).display !== 'none' && key.getClientRects().length > 0)
        .map((key) => key.textContent.trim())
    JS
  end

  # navigator.platform as browsers report it, and the label each must show. iPadOS reports
  # MacIntel like a Mac; Android reports Linux. Written out here, not taken from the layout.
  def platform_labels
    { 'MacIntel' => '⌘K', 'iPad' => '⌘K', 'iPhone' => '⌘K', 'iPod' => '⌘K',
      'Win32' => 'Ctrl K', 'Linux x86_64' => 'Ctrl K', 'Linux armv8l' => 'Ctrl K' }
  end

  def label_for(platform)
    platform_labels.fetch(platform) { raise "a platform this spec does not know: #{platform.inspect}" }
  end

  def own_label
    label_for(page.evaluate_script('navigator.platform'))
  end

  def field_focused?
    page.evaluate_script("document.activeElement === document.querySelector('#{field_css}')")
  end

  def measure(name, value)
    puts "MEASURE #{name}=#{value}"
  end

  def wait_for(description)
    Timeout.timeout(Capybara.default_max_wait_time) { sleep 0.05 until yield }
  rescue Timeout::Error
    raise "waited in vain for #{description}"
  end

  it 'has the surface, edge, radius, height, line and type of the field (light theme)' do
    open_notifications

    expect(page).to have_css(open_row_css) # the open row ("Mitteilungen"), the white tile
    expect(style(field_css, 'backgroundColor')).to eq(token('cream-100'))
    expect(style(field_css, 'backgroundColor')).not_to eq(style(open_row_css, 'backgroundColor'))
    %w[Top Right Bottom Left].each do |side|
      expect(style(field_css, "border#{side}Width")).to eq('1px')
      expect(style(field_css, "border#{side}Style")).to eq('solid')
      expect(style(field_css, "border#{side}Color")).to eq(token('cream-400'))
    end
    expect(style(field_css, 'borderRadius')).to eq('6px')
    field = box(field_css)
    row = box(row_below_css)
    magnifier = box("#{field_css} > i.bi-search")
    row_icon = box(row_below_icon_css)
    expect(field[:height]).to be_within(0.01).of(32)
    expect(magnifier[:left]).to be_within(0.5).of(row_icon[:left])
    expect(field[:left]).to be_within(0.5).of(row[:left])
    expect(field[:right]).to be_within(0.5).of(row[:right])
    expect(row[:top] - field[:bottom]).to be_within(0.5).of(6)
    expect(style(field_css, 'fontSize')).to eq('14px')
    expect(style("#{field_css} .nav-search__label", 'color')).to eq(token('cream-600'))
    keys = "#{field_css} .nav-search__keys"
    keys_box = box(keys)
    # At the right edge: the edge (1px) and the end padding (10px minus the edge) after the label.
    expect(field[:right] - keys_box[:right]).to be_within(0.5).of(10)
    expect(style(keys, 'fontSize')).to eq('11px')
    expect(style("#{keys} kbd", 'fontFamily')).to include('JetBrains Mono')
    expect(style(keys, 'color')).to eq(token('cream-600'))

    measure('background', style(field_css, 'backgroundColor'))
    measure('open_row_background', style(open_row_css, 'backgroundColor'))
    measure('border', "#{style(field_css, 'borderTopWidth')} #{style(field_css, 'borderTopStyle')} #{style(field_css, 'borderTopColor')}")
    measure('radius', style(field_css, 'borderRadius'))
    measure('height', field[:height])
    measure('magnifier_left_minus_row_icon_left', (magnifier[:left] - row_icon[:left]).round(2))
    measure('field_left_minus_row_left', (field[:left] - row[:left]).round(2))
    measure('field_right_minus_row_right', (field[:right] - row[:right]).round(2))
    measure('gap_to_row_below', (row[:top] - field[:bottom]).round(2))
    measure('field_right_minus_keys_right', (field[:right] - keys_box[:right]).round(2))
    measure('font_size', style(field_css, 'fontSize'))
    measure('keys', "#{style(keys, 'fontSize')} #{style("#{keys} kbd", 'fontFamily')}")
  end

  it 'darkens its edge under the pointer and takes the ink outline from the Tab key, never white' do
    open_notifications

    find(field_css).hover
    wait_for('the hover edge') { style(field_css, 'borderTopColor') == token('cream-500') }
    expect(style(field_css, 'borderTopColor')).to eq(token('cream-500'))
    expect(style(field_css, 'backgroundColor')).to eq(token('cream-100'))
    measure('hover_border', style(field_css, 'borderTopColor'))

    find('main', match: :first).hover
    # One step back from the field with Shift+Tab, then the field again with Tab.
    page.execute_script("document.querySelector('#{field_css}').focus()")
    page.send_keys(%i[shift tab])
    wait_for('focus off the field') { page.evaluate_script("document.activeElement !== document.querySelector('#{field_css}')") }
    page.send_keys(:tab)
    wait_for('focus on the field') { page.evaluate_script("document.activeElement === document.querySelector('#{field_css}')") }
    expect(page.evaluate_script("document.querySelector('#{field_css}').matches(':focus-visible')")).to be true
    expect(style(field_css, 'outlineWidth')).to eq('2px')
    expect(style(field_css, 'outlineStyle')).to eq('solid')
    expect(style(field_css, 'outlineColor')).to eq(token('ink'))
    expect(style(field_css, 'backgroundColor')).to eq(token('cream-100'))
    measure('focus_outline', "#{style(field_css, 'outlineWidth')} #{style(field_css, 'outlineStyle')} #{style(field_css, 'outlineColor')}")
  end

  it 'takes no outline when the pointer presses it (the mark is the keyboard\'s)' do
    open_notifications

    pointer = page.driver.browser.action
    pointer.move_to(find(field_css).native).click_and_hold.perform
    begin
      wait_for('focus on the field') { field_focused? }
      expect(page.evaluate_script("document.querySelector('#{field_css}').matches(':focus-visible')")).to be false
      expect(style(field_css, 'outlineStyle')).to eq('none')
      measure('pointer_focus_outline', style(field_css, 'outlineStyle'))
    ensure
      # Let go elsewhere: no click lands on the field, the layer stays shut.
      pointer.move_to(find('main', match: :first).native).release.perform
    end
  end

  # In the light theme the sidebar is cream-200 and the field one step lighter. In the dark and
  # the pop theme the sidebar is cream-100 itself (application.tailwind.css): the field shares
  # its surface there, and the edge, the magnifier and the words set it apart.
  { 'light' => :lighter, 'dark' => :same, 'pop' => :same }.each do |theme, against_sidebar|
    it "follows the tokens of the #{theme} theme, apart from the open row, with readable words" do
      open_notifications(theme: theme)

      surface = style(field_css, 'backgroundColor')
      edge = style(field_css, 'borderTopColor')
      sidebar = style('#sidebar', 'backgroundColor')
      expect(surface).to eq(token('cream-100'))
      expect(edge).to eq(token('cream-400'))
      expect(surface).not_to eq(style(open_row_css, 'backgroundColor'))
      expect(edge).not_to eq(sidebar)
      if against_sidebar == :lighter
        expect(luminance(surface)).to be > luminance(sidebar)
      else
        expect(surface).to eq(sidebar)
      end
      words = contrast(style("#{field_css} .nav-search__label", 'color'), surface)
      keys = contrast(style("#{field_css} .nav-search__keys", 'color'), surface)
      expect(words).to be >= 4.5
      expect(keys).to be >= 4.5
      measure("#{theme}_surface", surface)
      measure("#{theme}_sidebar", sidebar)
      measure("#{theme}_edge", edge)
      measure("#{theme}_open_row", style(open_row_css, 'backgroundColor'))
      measure("#{theme}_contrast_words", words.round(2))
      measure("#{theme}_contrast_keys", keys.round(2))
      measure("#{theme}_contrast_edge_against_sidebar", contrast(edge, sidebar).round(2))
    end
  end

  describe 'the shortcut label' do
    it 'shows exactly the label of the platform, also after a Turbo visit and back' do
      open_notifications

      expect(visible_key).to eq([own_label])
      measure('platform', page.evaluate_script('navigator.platform'))
      measure('visible_key', visible_key.first)

      page.execute_script('window.__sameDocument = true')
      within('#sidebar') { click_link I18n.t('navigation.times', locale: :de), match: :first }
      expect(page).to have_current_path(organisation_time_sessions_path(organisation), ignore_query: true)
      expect(page.evaluate_script('window.__sameDocument')).to be true # a Turbo visit, no reload
      expect(visible_key).to eq([own_label])

      page.go_back
      expect(page).to have_current_path(organisation_notifications_path(organisation), ignore_query: true)
      expect(visible_key).to eq([own_label])
    end

    it 'shows the label of every platform a browser may name' do
      browser = page.driver.browser
      visit organisation_notifications_path(organisation, state_filters: %w[read unread])
      own_agent = page.evaluate_script('navigator.userAgent')
      own_platform = page.evaluate_script('navigator.platform')
      begin
        platform_labels.each do |platform, label|
          browser.execute_cdp('Emulation.setUserAgentOverride', userAgent: own_agent, platform: platform)
          visit organisation_notifications_path(organisation, state_filters: %w[read unread])

          expect(page.evaluate_script('navigator.platform')).to eq(platform)
          expect(visible_key).to eq([label]), "#{platform}: #{visible_key.inspect}"
          measure("label_for_#{platform.tr(' ', '_')}", visible_key.first)
        end
      ensure
        browser.execute_cdp('Emulation.setUserAgentOverride', userAgent: own_agent, platform: own_platform)
      end
    end

    # Before the first paint: the head script marks <html> while the page is parsed, before any
    # script of the page runs (Turbo's turbo:load comes after, from a module).
    it 'marks the platform before any script of the page runs' do
      browser = page.driver.browser
      early = browser.execute_cdp('Page.addScriptToEvaluateOnNewDocument', source: <<~JS)
        document.addEventListener('readystatechange', () => {
          if (document.readyState === 'interactive' && window.__keysWhenParsed === undefined) {
            window.__keysWhenParsed = document.documentElement.getAttribute('data-keys')
          }
        })
      JS
      begin
        visit organisation_notifications_path(organisation, state_filters: %w[read unread])
        expect(page).to have_css(field_css)

        expect(page.evaluate_script('window.__keysWhenParsed')).to eq(own_label == '⌘K' ? 'apple' : 'other')
        measure('mark_when_parsed', page.evaluate_script('window.__keysWhenParsed'))
      ensure
        browser.execute_cdp('Page.removeScriptToEvaluateOnNewDocument', identifier: early['identifier'])
      end
    end
  end
end
