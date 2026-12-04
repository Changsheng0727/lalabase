# frozen_string_literal: true

require 'rails_helper'

# What: the dot at "Mehr" in the bottom bar of a phone, measured in a browser
#       at 390 px. With an unread conversation it is a circle of 6 px in the
#       colour of the --info token, it sits at the upper right of the icon,
#       inside the bar, on top of nothing but the icon's corner, and it leaves
#       the label alone. Without an unread conversation it is in the page and
#       out of sight.
# Why:  the dot is three utility classes in NeoMobileNavComponent and one seat
#       in components/mobile_app.css (.mobile-more-dot). A request spec reads
#       the classes and cannot tell whether the stylesheet that was built
#       knows them, whether the seat puts the dot on the label or outside the
#       bar, or whether anything is to be seen at all. Each example prints
#       what it measured (MEASURE ...), so a reader of the log sees the
#       numbers and not only a green line.
RSpec.describe 'The dot of unread messages at "Mehr" on a phone', :conversations_on, type: :system do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }

  let(:dot_selector) { '.mobile-bottom-links [data-notification-count-listener-target="dot"]' }

  before do
    Prosopite.pause
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: reader, organisation: organisation,
                          role: create(:admin_role, organisation: organisation), active: true)
    end
    sign_in reader
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                          deviceScaleFactor: 1, mobile: true)
  end

  # The browser outlives the example: without this every later spec runs on a phone.
  after do
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
    page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: false)
    Prosopite.resume
  end

  # Everything about the dot in one reading of the page: its computed style,
  # the token as the page defines it where the dot stands, and the boxes of
  # the dot, the icon it sits at, the label below, its bar item and the bar.
  def measure_dot
    page.evaluate_script(<<~JS)
      (() => {
        const dot = document.querySelector(#{dot_selector.to_json})
        const link = dot.closest('a')
        const style = getComputedStyle(dot)
        const box = element => {
          const rect = element.getBoundingClientRect()
          return { left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom }
        }
        const dotBox = box(dot)
        const hit = document.elementFromPoint((dotBox.left + dotBox.right) / 2, (dotBox.top + dotBox.bottom) / 2)
        return {
          label: link.querySelector(':scope > span:not(.mobile-nav-icon)').textContent.trim(),
          width: style.width, height: style.height, background: style.backgroundColor,
          radii: [style.borderTopLeftRadius, style.borderTopRightRadius,
                  style.borderBottomRightRadius, style.borderBottomLeftRadius],
          token: style.getPropertyValue('--info').trim(),
          on_top: hit === dot,
          dot: dotBox,
          icon: box(link.querySelector('.mobile-nav-icon i')),
          text: box(link.querySelector(':scope > span:not(.mobile-nav-icon)')),
          item: box(link),
          bar: box(document.querySelector('.mobile-bottom-bar')),
          window: { width: window.innerWidth, height: window.innerHeight }
        }
      })()
    JS
  end

  def numbers(value) = value.scan(/\d+(?:\.\d+)?/).map(&:to_f)

  def inside?(inner, outer)
    inner['left'] >= outer['left'] && inner['right'] <= outer['right'] &&
      inner['top'] >= outer['top'] && inner['bottom'] <= outer['bottom']
  end

  def apart?(one, other)
    one['right'] <= other['left'] || one['left'] >= other['right'] ||
      one['bottom'] <= other['top'] || one['top'] >= other['bottom']
  end

  it 'is a circle of 6 px in the colour of the info token, at the icon, inside the bar and off the label' do
    unread_conversation_rows(organisation: organisation, recipient: reader, author: author, posts: [1])

    visit organisation_root_path(organisation)

    expect(page).to have_css(dot_selector, visible: true, count: 1)
    measured = measure_dot
    dot = measured['dot']
    icon = measured['icon']

    puts "MEASURE dot_width=#{measured['width']}"
    puts "MEASURE dot_height=#{measured['height']}"
    puts "MEASURE dot_border_radius=#{measured['radii'].uniq.join(' ')}"
    puts "MEASURE dot_background=#{measured['background']}"
    puts "MEASURE info_token=#{measured['token']}"
    puts "MEASURE dot_box=left:#{(dot['left'] - icon['left']).round(2)},top:#{(dot['top'] - icon['top']).round(2)} " \
         "(icon #{(icon['right'] - icon['left']).round(2)}x#{(icon['bottom'] - icon['top']).round(2)})"

    # The item it sits in is "Mehr", and the window is the phone's.
    expect(measured['label']).to eq(I18n.t('mobile.more'))
    expect(measured['window']['width']).to eq(390)

    # A circle of 6 px.
    expect(measured['width']).to eq('6px')
    expect(measured['height']).to eq('6px')
    expect(measured['radii'].map { |radius| numbers(radius).first }).to all(be >= 3)

    # The colour of the token, as the page defines it, and nothing see-through.
    token = numbers(measured['token'])
    background = numbers(measured['background'])
    expect(token.size).to eq(3)
    expect(background.first(3)).to eq(token)
    expect(background.fetch(3, 1.0)).to eq(1.0)

    # At the upper right of the icon: its centre right of the icon's middle
    # and above it, and no further out than its own width.
    expect((dot['left'] + dot['right']) / 2).to be > (icon['left'] + icon['right']) / 2
    expect((dot['top'] + dot['bottom']) / 2).to be < (icon['top'] + icon['bottom']) / 2
    expect(dot['left'] - icon['right']).to be <= 6

    # Seen, inside its item and the bar, and off the label.
    expect(measured['on_top']).to be(true)
    expect(inside?(dot, measured['item'])).to be(true), "dot #{dot} leaves its item #{measured['item']}"
    expect(inside?(dot, measured['bar'])).to be(true), "dot #{dot} leaves the bar #{measured['bar']}"
    expect(measured['bar']['bottom']).to be <= measured['window']['height']
    expect(apart?(dot, measured['text'])).to be(true), "dot #{dot} covers the label #{measured['text']}"
  end

  it 'is in the page and out of sight while no conversation is unread' do
    visit organisation_root_path(organisation)

    # The bar and its item are there, so "no dot" is said about this page.
    expect(page).to have_css('.mobile-bottom-links a', text: I18n.t('mobile.more'), visible: true)
    expect(page).to have_css(dot_selector, visible: :all, count: 1)
    expect(page).to have_no_css(dot_selector, visible: true)

    size = page.evaluate_script(<<~JS)
      (() => {
        const rect = document.querySelector(#{dot_selector.to_json}).getBoundingClientRect()
        return [rect.width, rect.height]
      })()
    JS
    puts "MEASURE dot_without_unread=#{size.join('x')}"
    expect(size).to eq([0, 0])
  end
end
