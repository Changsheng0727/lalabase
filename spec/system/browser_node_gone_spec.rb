# frozen_string_literal: true

require 'rails_helper'

# What:  A driver answer that says an element left its document is read as a
#        stale element, so Capybara asks again (NodeGoneIsStale in
#        spec/support/capybara.rb).
# Type:  System spec with a real Chrome: the answer goes through Selenium's own
#        reading of an answer and through Capybara's waiting, the two places the
#        patch stands between.
# Why:   Chrome 158 answers a command about an element whose page is just being
#        replaced with `unknown error: unhandled inspector error: ... Node with
#        given id does not belong to the document`, where it used to say `stale
#        element reference`. Capybara 3.40.0 asks again after a stale element and
#        gives up at once on an unknown error. On 2026-12-05 that turned the
#        guards job red twice, in two unrelated files, each at a line that waits
#        for a page to change.
#
# When Chrome answers that way is chance, so the examples do not race a page.
# They hand the driver's HTTP client the answer chromedriver gave, for one kind
# of command, and count how often it was given: an example that passes without
# the answer having been given proves nothing.
RSpec.describe 'A driver answer about an element that left its document', type: :system do
  # Chromedriver's words on the CI runner, as the log of the red job has them.
  let(:node_gone) do
    'unknown error: unhandled inspector error: ' \
      '{"code":-32000,"message":"Node with given id does not belong to the document"}' \
      "\n  (Session info: chrome=158.0.8127.88)"
  end
  let(:queries) { %r{/elements\z} }
  let(:text_of_an_element) { %r{/element/[^/]+/text\z} }

  before { visit new_user_session_path }

  # Runs the block while the driver answers the commands whose address matches
  # `to` with an unknown error of that message, at most `times` times, and
  # returns how often it did. Every other command reaches the browser.
  def while_driver_answers(message, to:, times: Float::INFINITY)
    http = page.driver.browser.send(:bridge).http
    body = JSON.generate(value: { error: 'unknown error', message: message, stacktrace: '' })
    answered = 0
    allow(http).to receive(:call).and_wrap_original do |original, verb, url, command_hash|
      next original.call(verb, url, command_hash) unless answered < times && url.to_s.match?(to)

      answered += 1
      http.send(:create_response, 500, body, 'application/json')
    end
    yield
    answered
  ensure
    # The browser outlives the example, and its teardown talks to it as well.
    allow(http).to receive(:call).and_call_original
  end

  it 'asks again when a query is answered that way' do
    answered = while_driver_answers(node_gone, to: queries, times: 1) do
      expect(page).to have_no_css('#no-element-of-this-name', wait: 5)
    end

    expect(answered).to eq(1)
  end

  it 'asks again when the text of a found element is answered that way' do
    form = find('form')
    text = nil

    answered = while_driver_answers(node_gone, to: text_of_an_element, times: 1) { text = form.text }

    expect(answered).to eq(1)
    expect(text).to be_present
  end

  # Asking again is for a page that is changing. An answer that never changes
  # still fails, after the wait, and keeps the driver's words.
  it 'still fails when the driver keeps answering that way' do
    answered = while_driver_answers(node_gone, to: queries) do
      expect { page.has_no_css?('#no-element-of-this-name', wait: 0.5) }
        .to raise_error(Selenium::WebDriver::Error::StaleElementReferenceError, /does not belong to the document/)
    end

    expect(answered).to be > 1
  end

  # Only this one message is read as a stale element. Any other unknown error
  # is a browser or a driver in trouble, and waiting would only hide it.
  it 'leaves every other unknown error as it is, without asking again' do
    crashed = 'unknown error: session deleted because of page crash'

    answered = while_driver_answers(crashed, to: queries) do
      expect { page.has_no_css?('#no-element-of-this-name', wait: 5) }
        .to raise_error(Selenium::WebDriver::Error::UnknownError, /page crash/)
    end

    expect(answered).to eq(1)
  end
end
