# frozen_string_literal: true

require 'rails_helper'

# What:  A page of the test browser keeps the timing of every request it sends,
#        also beyond the 250 a browser keeps by itself (ResourceTimingRoom in
#        spec/support/capybara.rb).
# Type:  System spec. It starts browsers of its own, because the room is made
#        once per browser and has to be there in each of them.
# Why:   Specs count what a page sent through
#        performance.getEntriesByType('resource'). A browser keeps 250 of those
#        entries per document and drops every later one without a word. The
#        application loads each Stimulus controller and library as a module of
#        its own, and on 2026-12-06 two more of them filled the list at the
#        page's first load: the requests an example waited for were never
#        listed, and it failed on a count of none ("the second answer did not
#        happen" in spec/system/all_conversations_spec.rb, red in the guards
#        job). Nothing in the failure names the list.
RSpec.describe 'The resource timings of a page', type: :system do
  # More than a browser keeps by itself, whatever the page loaded before.
  let(:probes) { 260 }
  let(:send_probes) do
    <<~JS
      const [count, done] = arguments
      const sent = Array.from({ length: count }, (_, index) =>
        fetch(`/404.html?resource-timing-probe=${index}`).then((response) => response.text()))
      Promise.all(sent).then(() => done(true), () => done(false))
    JS
  end
  let(:listed_probes) do
    "performance.getEntriesByType('resource').filter((entry) => entry.name.includes('resource-timing-probe')).length"
  end

  # A session nobody used yet is a browser of its own.
  def in_a_new_browser
    Capybara.using_session("resource-timing-#{SecureRandom.hex(4)}") do
      yield
    ensure
      page.quit
    end
  end

  def expect_every_probe_listed
    expect(page.evaluate_async_script(send_probes, probes)).to be(true)
    expect(page.evaluate_script(listed_probes)).to eq(probes)
  end

  %i[selenium_chrome_headless selenium_chrome_headless_full].each do |driver|
    context "with #{driver}" do
      before { driven_by driver }

      it 'lists every request of a page, and of the page loaded after it' do
        in_a_new_browser do
          visit new_user_session_path
          expect_every_probe_listed

          # Another document starts with a list of its own: the room is made
          # for every document, not once for the one that was open.
          visit new_user_password_path
          expect(page.evaluate_script(listed_probes)).to eq(0)
          expect_every_probe_listed
        end
      end
    end
  end

  it 'makes the room again in the browser that follows one that was shut' do
    Capybara.using_session('resource-timing-again') do
      visit new_user_session_path
      page.quit

      visit new_user_session_path
      expect_every_probe_listed
    ensure
      page.quit
    end
  end
end
