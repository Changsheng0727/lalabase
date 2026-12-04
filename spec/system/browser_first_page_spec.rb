# frozen_string_literal: true

require 'rails_helper'

# What:  The first page a browser loads returns from `visit` with every Stimulus
#        controller registered (FirstPageListens in spec/support/capybara.rb).
# Type:  System spec. It starts a browser of its own, because only a Chrome with
#        an empty cache shows the gap.
# Why:   Stimulus loads its controllers as modules after the page shows. A Chrome
#        that never loaded them asks the server for each one, and for that long a
#        click or a change is heard by nobody. Since the guard list runs in parts
#        side by side, every process starts browsers of its own, and the file that
#        comes first in a process met that gap: four of the 47 browser files
#        failed every time they ran first (2026-12-04), and a new split of the
#        list picks other files.
RSpec.describe 'The first page of a browser', type: :system do
  # What the page's importmap names as a controller, and which of those are not
  # registered at the moment of asking. Asked once, without waiting: a matcher
  # that waits would be content with a page that listens a moment later.
  let(:controllers) do
    <<~'JS'
      (() => {
        const imports = JSON.parse(document.querySelector('script[type="importmap"]').text).imports
        const identifiers = Object.keys(imports)
          .filter((path) => /^controllers\/.*_controller$/.test(path))
          .map((path) => path.replace(/^controllers\//, "").replace("_controller", "").replace(/\//g, "--").replace(/_/g, "-"))
        const registered = window.Stimulus ? window.Stimulus.router.modulesByIdentifier : new Map()
        return { named: identifiers.length, missing: identifiers.filter((identifier) => !registered.has(identifier)) }
      })()
    JS
  end

  # A session nobody used yet is a Chrome with nothing in its cache.
  def in_a_new_browser
    Capybara.using_session("first-page-#{SecureRandom.hex(4)}") do
      yield
    ensure
      page.quit
    end
  end

  %i[selenium_chrome_headless selenium_chrome_headless_full].each do |driver|
    context "with #{driver}" do
      before { driven_by driver }

      it 'comes back from the first visit with every controller registered' do
        in_a_new_browser do
          visit new_user_session_path
          answer = page.evaluate_script(controllers)

          expect(answer['named']).to be >= Rails.root.glob('app/javascript/controllers/**/*_controller.js').size
          expect(answer['missing']).to eq([])
        end
      end
    end
  end

  # In the browser of the run, which is held at its first page only: here the
  # example waits for the scripts itself, then takes one controller away.
  it 'names a controller that is not registered, so the list above is not empty by itself' do
    visit new_user_session_path
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, 'the page still loads its controllers' if page.evaluate_script(controllers)['missing'].any?
    end
    page.execute_script('window.Stimulus.unload("preferences-autosave")')

    expect(page.evaluate_script(controllers)['missing']).to eq(['preferences-autosave'])
  end

  it 'asks the next page again after a page without the scripts' do
    in_a_new_browser do
      visit '/404.html'
      expect(page.evaluate_script('document.querySelector(\'script[type="importmap"]\')')).to be_nil

      visit new_user_session_path

      expect(page.evaluate_script(controllers)['missing']).to eq([])
    end
  end
end
