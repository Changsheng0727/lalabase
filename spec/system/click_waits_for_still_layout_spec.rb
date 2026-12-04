# frozen_string_literal: true

require 'rails_helper'

# What:  A browser click waits while a CSS transition moves the page, and clicks
#        once it has ended (ClickWhenStill in spec/support/capybara.rb).
# Type:  System spec, with both Selenium drivers of the suite.
# Why:   The driver measures where an element is, then presses and releases the
#        mouse there a moment later. A lane that slides open or shut moves the
#        rows between those steps. On 2026-12-04 a row clicked right after the
#        lane's ✕ got the press and the release on two different rows, the click
#        went to an ancestor of both, and the lane stayed shut: red in the guards
#        job, green on every local run.
#
# Whether such a click hits is chance, so these examples do not click into
# motion and hope. They ask WHEN the click arrived, measured by the page's own
# clock, which comes out the same on every machine. Without the wait the click
# arrives while the block above the button is still shrinking.
RSpec.describe 'A click while the page slides', type: :system do
  # A white layer over the sign-in page: a block that eases one property for
  # `slide_ms` (the slide), and below it a button and a checkbox. The page notes
  # when the slide started and ended and when each click arrived.
  def start_slide(slide_ms:, property: 'height')
    page.execute_script(<<~JS, slide_ms, property)
      const [slideMs, property] = arguments;
      document.body.insertAdjacentHTML("beforeend", `
        <div id="click-probe" style="position: fixed; inset: 0; z-index: 2147483647; background-color: #fff;">
          <div id="click-probe-slide" style="height: 200px; background-color: #fff;"></div>
          <button type="button" id="click-probe-button" style="display: block; width: 240px; height: 40px;">Probe</button>
          <input type="checkbox" id="click-probe-box" style="width: 24px; height: 24px;">
        </div>`);
      const probe = window.clickProbe = { clicks: [], started: null, ended: null };
      const slide = document.getElementById("click-probe-slide");
      for (const id of ["click-probe-button", "click-probe-box"]) {
        document.getElementById(id).addEventListener("click", () => probe.clicks.push(performance.now()));
      }
      slide.addEventListener("transitionend", () => { probe.ended = performance.now(); });
      slide.getBoundingClientRect();
      slide.style.transition = `${property} ${slideMs}ms linear`;
      if (property === "height") slide.style.height = "0px";
      else slide.style.backgroundColor = "#000";
      probe.started = performance.now();
    JS
  end

  def probe = page.evaluate_script('window.clickProbe')

  %i[selenium_chrome_headless selenium_chrome_headless_full].each do |driver|
    context "with #{driver}" do
      before do
        driven_by driver
        visit new_user_session_path
      end

      it 'clicks the button once the block above it has stopped shrinking' do
        start_slide(slide_ms: 600)
        find_by_id('click-probe-button').click

        expect(probe['clicks'].size).to eq(1)
        expect(probe['ended']).not_to be_nil
        expect(probe['clicks'].first).to be >= probe['ended']
      end

      it 'checks a box once the block above it has stopped shrinking' do
        start_slide(slide_ms: 600)
        check 'click-probe-box'

        expect(find_by_id('click-probe-box')).to be_checked
        expect(probe['ended']).not_to be_nil
        expect(probe['clicks'].first).to be >= probe['ended']
      end

      it 'does not wait for a transition that only repaints' do
        start_slide(slide_ms: 3000, property: 'background-color')
        find_by_id('click-probe-button').click

        expect(probe['clicks'].size).to eq(1)
        expect(probe['clicks'].first - probe['started']).to be < ClickWhenStill::MAX_WAIT_MS / 2
      end

      it 'clicks after MAX_WAIT_MS when the slide runs longer' do
        start_slide(slide_ms: 5000)
        find_by_id('click-probe-button').click

        expect(probe['clicks'].size).to eq(1)
        expect(probe['clicks'].first - probe['started']).to be >= ClickWhenStill::MAX_WAIT_MS
        expect(probe['ended']).to be_nil
      end
    end
  end
end
