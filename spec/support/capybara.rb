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

  # The other way round: a touch screen, no hover and a coarse pointer (hover 1
  # is "none", pointer 2 is "coarse"). Only the media queries change. WebDriver
  # still moves a mouse underneath, and the element it moves onto is in :hover,
  # the way a tapped element is on a phone. Used by
  # spec/system/hover_on_touch_screens_spec.rb.
  TOUCH = '--blink-settings=primaryHoverType=1,availableHoverTypes=1,primaryPointerType=2,availablePointerTypes=2'

  def self.with_touch(options)
    options.add_argument(TOUCH)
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
    selenium_chrome_headless_full: [1440, 900],
    # A tablet held sideways: wide enough for the desktop page.
    selenium_chrome_headless_touch: [1366, 1024]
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

# An element that left its document is a stale element.
#
# Chrome 158 answers a command about an element whose page is just being
# replaced with
#   unknown error: unhandled inspector error:
#   {"code":-32000,"message":"Node with given id does not belong to the document"}
# where the driver used to say `stale element reference`. Capybara 3.40.0 asks
# again after a stale element (Driver#invalid_element_errors) and gives up at
# once on an unknown error, so a line that waits for a page to change failed in
# the one moment it waits for. On 2026-12-05 that turned the guards job red
# twice, in two unrelated files (a `have_no_css` while a page left, the text of
# a heading while a page came back in another language).
#
# The answer is read as what it means, at the one place every command to the
# driver passes: this message becomes a StaleElementReferenceError with the
# driver's own words, and Capybara treats it as it treats every stale element
# (it asks again until its wait is over, then fails). Every other unknown error
# stays what it is: a browser or a driver in trouble, which waiting would hide.
# The patch does nothing once the driver names the case itself.
# Not covered, as with any stale element: a read outside Capybara's waiting
# (`all(...).map(&:text)` on elements of a page that is leaving).
# Guard: spec/system/browser_node_gone_spec.rb.
module NodeGoneIsStale
  NODE_GONE = 'Node with given id does not belong to the document'

  private

  def execute(*)
    super
  rescue ::Selenium::WebDriver::Error::UnknownError => e
    raise unless e.message.include?(NODE_GONE)

    raise ::Selenium::WebDriver::Error::StaleElementReferenceError, e.message
  end
end

Selenium::WebDriver::Remote::Bridge.prepend(NodeGoneIsStale)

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

# The first page a browser loads is held until its scripts listen.
#
# Stimulus loads every controller as a module of its own, after the page shows
# (controllers/index.js, eagerLoadControllersFrom). A Chrome that loaded them
# once takes them from its cache, and the gap between "the page shows" and "its
# buttons listen" is short. A Chrome that starts with an empty cache asks the
# server for every one of them, and for that long a change or a click is heard
# by nobody: nothing happens, and the example fails on what never appeared.
#
# While the guard list ran in one process, one example per driver met an empty
# cache. It runs in parts side by side now (script/guards), every process starts
# browsers of its own, and whichever file comes first in a process meets one. On
# 2026-12-04 four of the 47 browser files of the list failed that way every time
# they ran first (the preferences page, the people tabs, the page size of the
# saved filters, the waiting filters), and which file comes first changes with
# every new split of the list.
#
# So the first page of a browser that carries the application's scripts returns
# from `visit` only when every controller its importmap names is registered. A
# second session of an example (using_session) is a browser of its own and is
# held at its first page as well. A page without an importmap (a static page)
# loads nothing, and the next page is asked again.
# The wait ends after MAX_WAIT_S and says so: a controller that cannot be loaded
# never registers, and that is no reason to hold every example behind it.
# Not held: any later page. There the gap is short, not gone, and an example
# that acts right after a visit still waits for its controller
# (wait_for_stimulus in spec/support/stimulus_helpers.rb). Not seen: the
# optional Playwright driver.
# Guard: spec/system/browser_first_page_spec.rb.
module FirstPageListens
  MAX_WAIT_S = 30

  # null: the page has no importmap. The identifier of a path is built as
  # stimulus-loading builds it (registerControllerFromPath).
  LISTENING = <<~'JS'
    const map = document.querySelector('script[type="importmap"]');
    if (!map) return null;
    if (!window.Stimulus) return false;
    const registered = window.Stimulus.router.modulesByIdentifier;
    return Object.keys(JSON.parse(map.text).imports || {})
      .filter((path) => /^controllers\/.*_controller$/.test(path))
      .map((path) => path.replace(/^controllers\//, "").replace("_controller", "").replace(/\//g, "--").replace(/_/g, "-"))
      .every((identifier) => registered.has(identifier));
  JS

  def visit(path)
    super
    hold_first_page
  end

  private

  def hold_first_page
    return if @first_page_held

    @first_page_held = first_page_listens?
  end

  # true once a page with the application's scripts has them all, or the wait
  # ran out; nil while no such page was loaded. A page that cannot answer (it
  # is navigating on) is not counted. An open dialog raises as it would at the
  # next thing the example does: chromedriver dismisses it for the script.
  def first_page_listens?
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + MAX_WAIT_S
    loop do
      listening = browser.execute_script(LISTENING)
      return listening unless listening == false

      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        warn "The first page of this browser did not register every Stimulus controller within #{MAX_WAIT_S} s; going on."
        return true
      end
      sleep 0.05
    end
  rescue ::Selenium::WebDriver::Error::UnexpectedAlertOpenError
    raise
  rescue ::Selenium::WebDriver::Error::WebDriverError
    nil
  end
end

Capybara::Selenium::Driver.prepend(FirstPageListens)

# A page keeps the timing of every request it sends.
#
# Specs count what a page sent by itself through
# performance.getEntriesByType('resource') (the live loads and reads of an open
# conversation, the rows a list asks for again). A browser keeps 250 of those
# entries per document and drops every later one without a word, and the
# application loads each Stimulus controller and library as a module of its
# own: 236 of them on 2026-12-06, beside the styles and fonts. That day two new
# modules filled the list while the page loaded, the requests an example waited
# for were never listed, and it failed on a count of none ("the second answer
# did not happen" in spec/system/all_conversations_spec.rb, red in the guards
# job and nowhere near the change). The list had been two entries from full.
#
# So every document of a test browser starts with room for ENTRIES of them: a
# script the browser runs before any script of the page, registered once per
# browser, before its first visit. Asked of the browser itself and not kept as
# a flag on the driver: after `quit` the driver starts another browser, which
# knows nothing of the script.
# Not seen: a window an example opens (a target of its own), a browser that is
# no Chrome, the optional Playwright driver.
# Guard: spec/system/browser_resource_timing_spec.rb.
module ResourceTimingRoom
  ENTRIES = 5000
  SCRIPT = "performance.setResourceTimingBufferSize(#{ENTRIES})".freeze

  def visit(path)
    make_room_for_resource_timings
    super
  end

  private

  def make_room_for_resource_timings
    return if @resource_timing_room_in.equal?(browser)
    return unless browser.respond_to?(:execute_cdp)

    browser.execute_cdp('Page.addScriptToEvaluateOnNewDocument', source: SCRIPT)
    @resource_timing_room_in = browser
  end
end

Capybara::Selenium::Driver.prepend(ResourceTimingRoom)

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

# The faithful driver on a touch screen (LocalChrome.with_touch), CSS on.
Capybara.register_driver :selenium_chrome_headless_touch do |app|
  options = Selenium::WebDriver::Chrome::Options.new
  options.add_argument('--headless=new')
  options.add_argument('--no-sandbox')
  options.add_argument('--disable-dev-shm-usage')
  options.add_argument('--disable-gpu')
  options.add_argument(BrowserWindow.size_argument(:selenium_chrome_headless_touch))
  LocalChrome.with_touch(options)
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
