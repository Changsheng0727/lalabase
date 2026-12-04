# frozen_string_literal: true

# spec/support/capybara.rb
require 'capybara/rails'
require 'capybara/rspec'
require 'selenium-webdriver'

# ⚠️ Selenium Manager cannot run on an ARM dev machine.
#
# selenium-webdriver ships exactly ONE Linux binary and it is x86-64
# (bin/linux/selenium-manager); for macOS it ships a universal binary. That is
# the whole reason the same suite runs on the Mac and dies in the Parallels VM.
# On aarch64 the kernel rejects the binary with ENOEXEC, the POSIX fallback
# hands the file to /bin/sh, and the ELF bytes come back as
# `1: Syntax error: "(" unexpected` -- a message that says nothing about
# architecture and sends people looking for a broken shell script.
#
# Naming the driver ourselves skips the manager entirely: DriverFinder reads
# `service.class.driver_path` first and only calls Selenium Manager when that is
# nil (selenium-webdriver driver_finder.rb:47).
#
# This module is the ONE owner of those paths. rails_helper.rb used to repeat
# the decision inside a register_driver block, hardcoded to
# /usr/bin/chromedriver -- which is precisely the spelling several Chromium
# packages do not use, so the fallback into the manager happened anyway.
module LocalChrome
  # ENV first so a machine can override without a patch; then the spellings the
  # common Chromium packages actually install.
  DRIVER_CANDIDATES = [
    ENV.fetch('CHROMEDRIVER_BIN', nil),
    '/usr/bin/chromedriver',
    '/usr/lib/chromium-browser/chromedriver',
    '/usr/lib/chromium/chromedriver',
    '/snap/bin/chromium.chromedriver'
  ].compact.freeze

  # Only consulted when a driver was found: with driver_path set, DriverFinder
  # returns no browser_path, so Chrome is located by chromedriver itself. On a
  # machine where that fails, CHROME_BIN names the browser explicitly.
  BROWSER_CANDIDATES = [
    ENV.fetch('CHROME_BIN', nil),
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
    '/usr/bin/google-chrome'
  ].compact.freeze

  def self.driver_path
    @driver_path ||= DRIVER_CANDIDATES.find { |candidate| executable?(candidate) }
  end

  def self.browser_binary
    @browser_binary ||= BROWSER_CANDIDATES.find { |candidate| executable?(candidate) }
  end

  def self.executable?(candidate)
    !candidate.to_s.empty? && File.executable?(candidate)
  end

  # Every Chrome driver below goes through this, so the ARM workaround cannot be
  # half-applied by adding a fourth driver that forgets it.
  def self.apply_binary(options)
    options.binary = browser_binary if browser_binary
    options
  end

  # A desktop test browser has a mouse, on every machine. Headless Chrome
  # answers the media queries hover and pointer from the input devices it
  # finds: on a Mac a mouse ((hover: hover), (pointer: fine)), on a CI runner
  # none at all ((hover: none), (pointer: none)). The inbox lays its rows out
  # for a touch screen under (hover: none) (the "···" always shown, no
  # checkbox on hover), so the same spec saw the desktop page on a Mac and
  # the touch page in CI, and four examples of spec/system/inbox_spec.rb were
  # red in CI only (2026-11-09 to 2026-11-11). Blink's own numbers: hover 2
  # is "hover", pointer 4 is "fine". Guard: spec/system/test_browser_pointer_spec.rb.
  MOUSE = '--blink-settings=primaryHoverType=2,availableHoverTypes=2,primaryPointerType=4,availablePointerTypes=4'

  def self.with_mouse(options)
    options.add_argument(MOUSE)
    options
  end
end

# The window a driver's browser opens with, and goes back to after every example.
#
# One Chrome per driver lives for the whole run, and a resize outlives the
# example that made it. Until 13.11.2026 nothing put the window back, so what an
# example saw depended on the files before it: all_inboxes_spec left 1440 x 1000
# and column_picker_spec then measured a table whose columns were still easing,
# session_timeout_spec left 1440 x 900 and ticket_waiting_list_spec lost the
# column it looks for, which only fits beside the lane at 1920. Each of them was
# green alone and red in the full run, in the same order every time.
#
# The sizes stand here once: the drivers below and in rails_helper.rb read their
# --window-size from this table. A driver that is not listed (the marketing
# screenshots bring their own) is left alone. Guard:
# spec/system/browser_window_reset_spec.rb.
module BrowserWindow
  SIZES = {
    selenium_chrome_headless: [1920, 1080],
    selenium_chrome: [1920, 1080],
    selenium_chrome_headless_full: [1440, 900]
  }.freeze

  def self.size_argument(driver)
    "--window-size=#{SIZES.fetch(driver).join(',')}"
  end

  # The session an example ended with is the one whose window it may have
  # changed (a driven_by in the group's own before block included).
  def self.restore(session = Capybara.current_session)
    size = SIZES[session.mode]
    return unless size

    window = session.driver.browser.manage.window
    current = window.size
    window.resize_to(*size) unless [current.width, current.height] == size
  end
end

# Capybara's reset under Chrome 158 and later.
#
# Capybara 3.40.0 ends every browser example with one CDP call,
# Storage.clearDataForOrigin(origin: '*', storageTypes: 'cookies,local_storage')
# (driver_specializations/chrome_driver.rb, #reset!). Chrome 158 refuses the
# wildcard with `invalid argument: * is not a valid URL`, raised in the after
# hook of every system example. When the CI runner moved to Chrome 158 (between
# 2026-11-27 and 2026-11-29) the guards job failed 284 examples that way, each
# in its teardown and none in what it tests.
#
# The same two things are cleared in two calls the browser still takes: every
# cookie, and the local storage of the one origin the examples visit, the
# Capybara server (no spec sets an app_host; a spec that does must add its
# origin here). Every other CDP call passes through unchanged, so the patch
# does nothing once Capybara stops sending the wildcard.
# Older Chrome keeps its wildcard reset: it also clears session storage, which
# an explicit origin does not clear in those versions.
# Guard: spec/system/browser_storage_reset_spec.rb.
module ChromeStorageReset
  WILDCARD = '*'
  EXPLICIT_ORIGIN_VERSION = 158

  private

  def execute_cdp(cmd, params = {})
    return super unless cmd == 'Storage.clearDataForOrigin' && params[:origin] == WILDCARD
    return super if chromedriver_version < EXPLICIT_ORIGIN_VERSION

    types = params[:storageTypes].to_s.split(',')
    super('Network.clearBrowserCookies', {}) if types.include?('cookies')
    origin = Capybara.current_session.server&.base_url
    return unless origin && types.include?('local_storage')

    super('Storage.clearDataForOrigin', { origin: origin, storageTypes: 'local_storage' })
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageReset)

# A click waits until nothing on the page slides.
#
# The driver clicks in steps: it measures where the element is, then presses
# and releases the mouse at that point, with a frame or more between the steps
# on a busy machine. While a CSS transition moves the page (a lane opens and
# shuts by easing the grid's columns for 0.25 s, layout.css), the element moves
# between those steps. The click lands beside it, or the press and the release
# land on two different elements and Chrome sends the click to an ancestor of
# both: nothing happens, and the driver reports success. On 2026-12-04 the
# guards job was red that way: the row clicked right after the lane's ✕ stood
# 39 px lower than 40 ms later, when the list head had widened into one line,
# and the lane stayed shut (spec/system/inbox_conversations_spec.rb). Until then
# each such click got a wait_until_still of its own once it had failed.
#
# So every click of a Selenium driver, and what clicks for it (check, choose,
# select), first waits while a CSS transition runs that moves or resizes
# something. The browser names them itself (document.getAnimations); one that
# only repaints (a colour, the opacity, a shadow) moves nothing and is not
# waited for. The wait ends after MAX_WAIT_MS whatever runs, and a page that
# cannot answer (it is navigating) is clicked at once, as before.
# Not seen: motion a script drives (a smooth scroll), a row a stream inserts
# above the target, the optional Playwright driver.
# Guard: spec/system/click_waits_for_still_layout_spec.rb.
module ClickWhenStill
  MAX_WAIT_MS = 1000

  # Transitions that repaint and move nothing; so does every property whose name
  # ends in "color".
  PAINT_ONLY = %w[opacity visibility box-shadow text-shadow filter backdrop-filter fill stroke].freeze

  SETTLE = <<~JS
    const [paintOnly, maxWaitMs, done] = arguments;
    if (typeof document.getAnimations !== "function") return done(0);
    const until = performance.now() + maxWaitMs;
    const moving = () => document.getAnimations().filter((animation) =>
      animation instanceof CSSTransition && animation.playState === "running" &&
      !animation.transitionProperty.endsWith("color") && !paintOnly.includes(animation.transitionProperty));
    const settle = () => {
      const running = moving();
      const left = until - performance.now();
      if (running.length === 0 || left <= 0) return done(running.length);
      Promise.race([
        Promise.allSettled(running.map((animation) => animation.finished)),
        new Promise((resolve) => setTimeout(resolve, left))
      ]).then(settle);
    };
    settle();
  JS

  def click(*, **)
    wait_until_layout_still
    super
  end

  def right_click(*, **)
    wait_until_layout_still
    super
  end

  def double_click(*, **)
    wait_until_layout_still
    super
  end

  private

  # One round trip, straight to the browser: Capybara's evaluate_async_script
  # would set the script timeout first, a second one on every click.
  # A dialog that is already open is not passed over: chromedriver dismisses it
  # for the script, and the click would then go on as if nothing had been open.
  # It raises as the click itself raised before.
  def wait_until_layout_still
    driver.browser.execute_async_script(SETTLE, PAINT_ONLY, MAX_WAIT_MS)
  rescue ::Selenium::WebDriver::Error::UnexpectedAlertOpenError
    raise
  rescue ::Selenium::WebDriver::Error::WebDriverError
    nil
  end
end

Capybara::Selenium::Node.prepend(ClickWhenStill)

# On macOS nothing is found here and nothing is set: the universal binary works,
# and Selenium Manager keeps doing its job.
Selenium::WebDriver::Chrome::Service.driver_path = LocalChrome.driver_path if LocalChrome.driver_path

# Configure Capybara to use Chrome in headless mode
Capybara.register_driver :selenium_chrome_headless do |app|
  options = Selenium::WebDriver::Chrome::Options.new

  # Add arguments for headless mode
  options.add_argument('--headless=new') # Use new headless mode
  options.add_argument('--no-sandbox')
  options.add_argument('--disable-dev-shm-usage')
  options.add_argument('--disable-gpu')
  options.add_argument(BrowserWindow.size_argument(:selenium_chrome_headless))
  LocalChrome.with_mouse(options)

  # Disable images and CSS for faster tests
  options.add_preference('profile.default_content_setting_values.images', 2)
  options.add_preference('profile.managed_default_content_settings.stylesheets', 2)

  Capybara::Selenium::Driver.new(
    app,
    browser: :chrome,
    options: LocalChrome.apply_binary(options)
  )
end

# Configure Capybara for non-headless Chrome (for debugging)
Capybara.register_driver :selenium_chrome do |app|
  options = Selenium::WebDriver::Chrome::Options.new

  options.add_argument('--no-sandbox')
  options.add_argument('--disable-dev-shm-usage')
  options.add_argument(BrowserWindow.size_argument(:selenium_chrome))

  Capybara::Selenium::Driver.new(
    app,
    browser: :chrome,
    options: LocalChrome.apply_binary(options)
  )
end

# CSS-/JS-faithful headless driver for visual & JS tests (inbox E2E).
# Unlike :selenium_chrome_headless, CSS + images stay ON, because
# otherwise we cannot correctly check Tailwind visibility (hidden/display:none),
# pane visibility and layout.
Capybara.register_driver :selenium_chrome_headless_full do |app|
  options = Selenium::WebDriver::Chrome::Options.new
  options.add_argument('--headless=new')
  options.add_argument('--no-sandbox')
  options.add_argument('--disable-dev-shm-usage')
  options.add_argument('--disable-gpu')
  options.add_argument(BrowserWindow.size_argument(:selenium_chrome_headless_full))
  LocalChrome.with_mouse(options)
  Capybara::Selenium::Driver.new(app, browser: :chrome, options: LocalChrome.apply_binary(options))
end

# Optional Playwright driver — only registered when the gem
# capybara-playwright-driver is installed. This keeps the default
# (Selenium) run independent of a Playwright installation.
begin
  require 'capybara/playwright/driver'
  Capybara.register_driver :playwright do |app|
    Capybara::Playwright::Driver.new(app, browser_type: :chromium, headless: true)
  end
rescue LoadError
  # capybara-playwright-driver not installed → :playwright not available.
end

# Set default driver
Capybara.default_driver = :rack_test
Capybara.javascript_driver = :selenium_chrome_headless

# Configure Capybara settings
Capybara.default_max_wait_time = 5
Capybara.server = :puma, { Silent: true }

# Configure for system tests
RSpec.configure do |config|
  config.before(:each, type: :system) do
    driven_by :selenium_chrome_headless
  end

  config.before(:each, type: :system, js: true) do
    driven_by :selenium_chrome_headless
  end

  # Allow using selenium_chrome for debugging specific tests
  config.before(:each, type: :system, debug: true) do
    driven_by :selenium_chrome
  end

  # Inbox E2E specs: driver switchable via ENV.
  #   Default              → :selenium_chrome_headless_full (CSS/JS-faithful)
  #   E2E_DRIVER=playwright → :playwright (needs capybara-playwright-driver)
  # Example: E2E_DRIVER=playwright bundle exec rspec spec/system/inbox_spec.rb
  config.before(:each, :inbox_e2e) do
    if ENV['E2E_DRIVER'].to_s.downcase == 'playwright'
      unless Capybara.drivers.key?(:playwright)
        raise 'E2E_DRIVER=playwright gesetzt, aber capybara-playwright-driver ist ' \
              'nicht installiert. Siehe doc/inbox_qa_matrix.md (Setup-Abschnitt).'
      end
      driven_by :playwright
    else
      driven_by :selenium_chrome_headless_full
    end
  end

  # An example leaves the window as it found it (BrowserWindow above). After,
  # not before: a group may choose its driver in its own before block, which
  # runs after every hook of this file, and only at the end is it known which
  # browser the example used.
  config.after(:each, type: :system) do
    BrowserWindow.restore
  end
end
