# frozen_string_literal: true

require 'rails_helper'

# What:  Capybara's reset after a browser example clears what the page stored
#        and does not fail (ChromeStorageReset in spec/support/capybara.rb).
# Type:  System spec. Each driver keeps one Chrome for the whole run, so cookies
#        and local storage are state every browser example shares.
# Why:   Capybara 3.40.0 clears cookies and local storage with the CDP call
#        Storage.clearDataForOrigin for the origin '*'. Chrome 158 refuses that
#        origin (`invalid argument: * is not a valid URL`), so the after hook of
#        every system example raised. On the CI runner that was 284 failures in
#        one guards run (2026-11-29), each in a teardown, none in a spec.
#
# Each driver gets two examples. Both expect empty stores at their start and
# leave a cookie, local storage and session storage behind, so whichever runs
# second fails when the reset clears nothing. Under Chrome 158 without the patch
# the first one already fails, in its teardown.
RSpec.describe 'Browser storage between examples', type: :system do
  let(:probe) { 'lalabase_storage_reset_probe' }

  def probe_cookie?
    page.driver.browser.manage.all_cookies.any? { |cookie| cookie[:name] == probe }
  end

  def probe_entry(storage = :localStorage)
    page.evaluate_script("window.#{storage}.getItem('#{probe}')")
  end

  %i[selenium_chrome_headless selenium_chrome_headless_full].each do |driver|
    context "with #{driver}" do
      before { driven_by driver }

      2.times do |round|
        it "finds no cookie or browser storage entry of an earlier example (#{round + 1})" do
          visit new_user_session_path

          expect(probe_cookie?).to be(false)
          expect(probe_entry).to be_nil
          expect(probe_entry(:sessionStorage)).to be_nil

          page.execute_script("document.cookie = '#{probe}=1; path=/'")
          page.execute_script("window.localStorage.setItem('#{probe}', '1')")
          page.execute_script("window.sessionStorage.setItem('#{probe}', '1')")
          expect(probe_cookie?).to be(true)
          expect(probe_entry).to eq('1')
          expect(probe_entry(:sessionStorage)).to eq('1')
        end
      end
    end
  end
end
