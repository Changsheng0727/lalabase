# frozen_string_literal: true

require 'rails_helper'

# A starter question of the overview in a real browser (plan of the overview 5.8, D2): a click
# opens the assistant's lane and asks the question as the first message of a NEW thread, once;
# a draft standing in the lane's field is kept, and nothing is sent. Which question does what
# without a browser: spec/javascript/lib/assistant_starter.test.js; where they stand:
# spec/requests/organisations/overview_starter_questions_spec.rb.
RSpec.describe 'Starter questions on the overview', type: :system do
  before { driven_by :selenium_chrome_headless_full }
  before { Prosopite.pause }
  after { Prosopite.resume }

  let(:organisation) do
    create(:organisation, assistant_enabled: true, ai_enabled: true,
                          ai_provider: 'openai', ai_access_token: 'sk-org-own-1234567890abcdef')
  end
  let(:user) { create(:user) }
  let(:question) { I18n.t('overview.starter_questions.start_today') }

  before do
    ActsAsTenant.current_tenant = organisation
    role = create(:admin_role, organisation: organisation)
    create(:permission, role: role, category: 'assistant', action: 'use_assistant', allowed: true)
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    sign_in user
  end

  after { ActsAsTenant.current_tenant = nil }

  def threads = ActsAsTenant.with_tenant(organisation) { Chat.where(user: user).order(:created_at).to_a }
  def first_question(chat) = ActsAsTenant.with_tenant(organisation) { chat.chatposts.order(:created_at).first.content.to_s }

  def ask(from: '#overview')
    within("#{from} nav[data-starter-questions]") { click_button question }
  end

  it 'opens the lane and asks the question as the first message of a new thread, once' do
    visit organisation_root_path(organisation)
    expect(page).to have_no_css('#assistant_panel textarea', visible: true)

    ask

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(threads.size).to eq(1)
    expect(first_question(threads.first)).to include(question)
    expect(ActsAsTenant.with_tenant(organisation) { Chatpost.where(chat: threads.first).count }).to eq(1)
  end

  it 'starts a thread of its own beside the one the lane shows' do
    earlier = ActsAsTenant.with_tenant(organisation) do
      create(:chat, :org_thread, organisation: organisation, user: user).tap do |chat|
        chat.chatposts.first.update!(user: user, content: 'Eine fruehere Frage')
      end
    end
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click
    expect(page).to have_css('#assistant_panel [data-chat-role]', text: 'Eine fruehere Frage')

    ask

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(page).to have_no_css('#assistant_panel [data-chat-role]', text: 'Eine fruehere Frage')
    expect(threads.size).to eq(2)
    expect(first_question(threads.last)).to include(question)
    expect(ActsAsTenant.with_tenant(organisation) { earlier.chatposts.count }).to eq(1)
  end

  it 'sends the question when an earlier thread finishes rendering after the starter request begins' do
    earlier = ActsAsTenant.with_tenant(organisation) { create(:chat, :org_thread, organisation: organisation, user: user) }
    visit organisation_root_path(organisation)
    page.execute_script(<<~JS)
      const frame = document.getElementById("assistant_panel_body")
      frame.addEventListener("turbo:before-frame-render", event => {
        event.preventDefault()
        frame.dataset.renderPaused = ""
        frame.addEventListener("turbo:before-fetch-request", () => event.detail.resume(), { once: true })
      }, { once: true })
    JS
    find('#assistant-panel-trigger').click
    expect(page).to have_css('#assistant_panel_body[data-render-paused]', visible: :all)

    ask

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(threads.map(&:id)).to start_with(earlier.id)
    expect(threads.size).to eq(2)
    expect(first_question(threads.last)).to include(question)
  end

  # Holds every request whose address names a starter until releaseStarter(), and counts them.
  def hold_starter_requests
    page.execute_script(<<~JS)
      const send = window.fetch
      window.starterGate = new Promise((resolve) => { window.releaseStarter = resolve })
      window.starterRequests = 0
      window.fetch = function (input, init) {
        if (!String(input instanceof Request ? input.url : input).includes("starter=")) return send.call(this, input, init)
        window.starterRequests += 1
        return window.starterGate.then(() => send.call(this, input, init))
      }
      document.body.dataset.before = ""
    JS
  end

  # Asks, then visits a page while the new thread's load is on its way, then lets it answer.
  def ask_during_a_page_visit
    hold_starter_requests
    ask
    expect(page).to have_css('#assistant_panel', visible: true)
    expect(page.evaluate_script('window.starterRequests')).to eq(1)
    page.execute_script("Turbo.visit(#{organisation_root_path(organisation).to_json})")
    expect(page).to have_no_css('body[data-before]')
    expect(page).to have_css('#overview nav[data-starter-questions]')
    expect(page.evaluate_script('window.starterRequests')).to be >= 2
    page.execute_script('window.releaseStarter()')
  end

  # A page visit moves the lane into the next page: Turbo cancels the frame's request on the way
  # out and asks the same address again on the way in. That is still the load the click started,
  # so the question goes with it.
  it 'sends the question when a page visit starts its load again' do
    visit organisation_root_path(organisation)

    ask_during_a_page_visit

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(threads.size).to eq(1)
    expect(first_question(threads.first)).to include(question)
  end

  # The thread on screen still waits for its answer, so after a visit the lane fetches it again
  # (resyncIfAwaitingAnswer). Not while a starter's load is on its way: that fetch took the place
  # of the load, the old thread came back, and the question was gone.
  it 'sends the question when the thread on screen still waits for its answer' do
    ActsAsTenant.with_tenant(organisation) do
      create(:chat, :org_thread, organisation: organisation, user: user).tap do |chat|
        chat.chatposts.first.update!(user: user, content: 'Eine fruehere Frage')
      end
    end
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click
    expect(page).to have_css('#assistant_panel [data-chat-role]', text: 'Eine fruehere Frage')

    ask_during_a_page_visit

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(page).to have_no_css('#assistant_panel [data-chat-role]', text: 'Eine fruehere Frage')
    expect(threads.size).to eq(2)
    expect(first_question(threads.last)).to include(question)
  end

  # The question waits for the load its click started, and for no other. Until 2026-12-08 it
  # waited for whichever load of the lane came next: after a load that failed, a click on
  # "Neuer Chat" sent the question without anybody asking.
  it 'forgets the question when its new thread could not be loaded' do
    ActsAsTenant.with_tenant(organisation) do
      create(:chat, :org_thread, organisation: organisation, user: user).tap do |chat|
        chat.chatposts.first.update!(user: user, content: 'Eine fruehere Frage')
      end
    end
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click
    expect(page).to have_css('#assistant_panel [data-chat-role]', text: 'Eine fruehere Frage')
    page.execute_script(<<~JS)
      document.addEventListener("turbo:fetch-request-error", () => document.documentElement.dataset.laneFailed = "")
    JS
    browser = page.driver.browser
    browser.execute_cdp('Network.enable')
    browser.execute_cdp('Network.setBlockedURLs', urls: ['*new=1*'])

    ask
    expect(page).to have_css('html[data-lane-failed]', visible: :all)
    browser.execute_cdp('Network.setBlockedURLs', urls: [])
    # A form sent from the lane says so before the lane's own load has ended: the starter
    # sends in the frame's own listener, which runs before this one on the document.
    page.execute_script(<<~JS)
      document.addEventListener("submit", (event) => {
        if (event.target.closest("#assistant_panel")) document.documentElement.dataset.laneSent = ""
      }, true)
      document.addEventListener("turbo:frame-load", (event) => {
        if (event.target.id === "assistant_panel_body") document.documentElement.dataset.laneLoaded = ""
      })
    JS
    within('#assistant_panel') { find("a[aria-label='#{I18n.t('views.organisations.assistant_panels.shell.new_chat')}']").click }

    expect(page).to have_css('html[data-lane-loaded]', visible: :all)
    expect(page).to have_no_css('html[data-lane-sent]', visible: :all)
    expect(find('#assistant_panel textarea').value).to eq('')
    expect(threads.size).to eq(1)
  ensure
    page.driver.browser.execute_cdp('Network.setBlockedURLs', urls: []) if page.driver.respond_to?(:browser)
  end

  it 'keeps a draft standing in the field and sends nothing' do
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click
    field = find('#assistant_panel textarea')
    field.fill_in(with: 'Halb geschrieben')

    ask

    expect(find('#assistant_panel textarea').value).to eq('Halb geschrieben')
    expect(page).to have_no_css('#assistant_panel [data-chat-role]')
    expect(threads).to be_empty

    ask(from: '#assistant_panel')

    expect(find('#assistant_panel textarea').value).to eq('Halb geschrieben')
    expect(threads).to be_empty
  end

  it 'asks from the empty lane as well' do
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click

    ask(from: '#assistant_panel')

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(threads.size).to eq(1)
    expect(first_question(threads.first)).to include(question)
  end
end
