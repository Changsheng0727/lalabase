# frozen_string_literal: true

require 'rails_helper'

# "Übersetzen" at a message somebody else wrote in a conversation, with a real
# browser and real clicks. The action is an icon button at the end of the head
# row of the message ("the link" below, as its target is called): what it says
# is its name and its tooltip.
#
# What the browser adds to the request spec of the door
# (spec/requests/organisations/conversation_post_translations_spec.rb):
# * a click puts the translation in the PLACE of the original, and the same
#   link gives the original back;
# * the button is an icon and stays one: its name says what a click does, a
#   turning sign stands in it while the answer is on its way, and it is drawn
#   pressed while the translation stands there;
# * the server is asked once: a second look at the translation, and a page that
#   was loaded again, ask nobody (the model here is asked once, and the page
#   sends no request);
# * a translation is drawn as text, whatever a model wrote into it;
# * a refusal stands under the message, and the original stays;
# * before the click the link names the provider the text goes to; with a
#   mouse that sentence shows only while the pointer or the keyboard is on the
#   link itself;
# * with a mouse the link shows only at the message the pointer or the keyboard
#   is on, and stays while a translation stands in the place of the original;
#   on a touch screen it always shows.
#
# The model is stubbed at the routing seam and answers "[<language>] <text>".
# Every text and person here is invented.
RSpec.describe 'Translating a message somebody else wrote', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH', ai_enabled: true) }
  let(:admin_role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:member_role) { create(:role, organisation: organisation, title: 'Mitarbeit') }
  # Writes in English.
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  # Reads German.
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser', language_preference: 'de') }
  let(:provider) do
    instance_double(Lalabase::Llm::OpenAiProvider, billing_credential: nil, provider_name: 'openai', api_base: nil)
  end
  # Every text the model was handed, in order.
  let(:sent_to_model) { [] }
  # What the model answers for a text; by default the text with its language in front.
  let(:model_answer) { ->(language, text) { "[#{language}] #{text}" } }
  let(:message) { "Hello Ben, thanks for the welcome.\n\nI will look through the project first and then write a short proposal." }
  let(:conversation) do
    result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                            params: { body: message, recipient_ids: [ben.id] })
    result.success? ? result.resource : raise(result.errors.to_s)
  end
  let(:first_post) { ConversationPost.where(conversation_id: conversation.id).in_order.first }

  let(:translate) { sentence('components.translate.button') }
  let(:show_original) { sentence('components.translate.show_original') }
  let(:translated_mark) { sentence('components.translate.translated', language: 'Deutsch') }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: ada, organisation: organisation, role: admin_role, active: true)
    create(:membership, user: ben, organisation: organisation, role: member_role, active: true)
    allow_any_instance_of(Organisation).to receive(:has_valid_ai_configuration?).and_return(true)
    allow(Lalabase::Llm::Factory).to receive(:for_feature).with(:draft_translation, anything).and_return(provider)
    allow(Lalabase::Llm::UsageTracking).to receive(:record)
    allow(provider).to receive(:chat) do |messages:, **|
      text = messages.last.fetch(:content)
      sent_to_model << text
      language = messages.first.fetch(:content)[/Translate it into (\w+)\./, 1]
      { content: model_answer.call(language, text), stop_reason: 'stop', model_used: 'small-model', token_usage: {} }
    end
    conversation
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  # A text of the page. It has to exist: a missing translation is a text as well.
  def sentence(key, **options) = I18n.t(key, **options, raise: true)

  def open_conversation(reader = ben)
    sign_in reader
    visit organisation_conversation_path(organisation, conversation)
    expect(page).to have_css("#conversation_post_#{first_post.id}")
    wait_for_translate_link
  end

  # The link is served by two controllers: the one that translates and the one
  # that shows it at the message the pointer is on.
  def wait_for_translate_link
    wait_for_stimulus('[data-controller~="conversation-translate"]', 'conversation-translate')
    wait_for_stimulus('[data-controller~="hover-reveal"]', 'hover-reveal')
  end

  # The pointer on a message, as a reader's is before they click its link. From
  # somewhere else first: a pointer that already rests there moves nothing.
  def point_at(element = post_element)
    point_away
    element.hover
  end

  def point_away = page.document.find('[data-conversation-name]').hover

  def post_of(post) = page.document.find("#conversation_post_#{post.id}")

  # From the document, not from the scope of a `within`: these are asked inside one.
  def post_element = page.document.find("#conversation_post_#{first_post.id}")
  def original = post_element.find('[data-conversation-post-body]', visible: :all)
  def translation = post_element.find('[data-conversation-translation="translation"]', visible: :all)
  def kept = ConversationPost.find(first_post.id).translations

  # Counts what the page sends from now on.
  def count_requests
    page.execute_script(<<~JS)
      const url = document.querySelector("[data-conversation-translate-target=link]").dataset.url
      window.__sent = 0
      const send = window.fetch
      window.fetch = (input, options) => {
        if (input === url && options?.method === "POST") window.__sent += 1
        return send(input, options)
      }
    JS
  end

  def requests_sent = page.evaluate_script('window.__sent')

  it 'puts the translation in the place of the original, gives the original back, and asks the model once' do
    open_conversation
    point_at

    within(post_element) do
      expect(page).to have_button(translate)
      expect(page).to have_no_text(translated_mark)
      # Before the click: where the text goes.
      expect(find_button(translate)[:title]).to include(AiCredential.provider_display_names.fetch('openai'))

      click_button translate

      expect(page).to have_button(show_original)
      expect(page).to have_text(translated_mark)
      expect(translation).to be_visible
      expect(translation).to have_css('p', count: 2)
      expect(translation).to have_css('p', text: '[German] Hello Ben, thanks for the welcome.', exact_text: true)
      expect(original).not_to be_visible
      expect(find_button(show_original)[:title]).to eq(show_original)

      click_button show_original

      expect(page).to have_button(translate)
      expect(page).to have_no_text(translated_mark)
      expect(original).to be_visible
      expect(translation).not_to be_visible
      expect(original).to have_text('Hello Ben, thanks for the welcome.')

      count_requests
      click_button translate

      expect(page).to have_button(show_original)
      expect(translation).to be_visible
      expect(translation).to have_text('[German] Hello Ben')
    end
    expect(requests_sent).to eq(0)
    expect(sent_to_model).to eq([message])
    expect(kept).to eq('de' => "[German] #{message}")
  end

  # A word written into the button would take the place of its icon: until the
  # action became an icon, the page wrote "Übersetzen" and "Original zeigen"
  # into it.
  it 'is an icon at the end of the head row, named for what a click does and drawn pressed while the translation stands' do
    open_conversation
    point_at

    button = post_element.find_button(translate)
    expect(button.text).to eq('')
    expect(button).to have_css('i.bi-translate')
    # Behind the name and the clock, at the edge of the message.
    clock = post_element.find('time')
    expect(button.rect.x).to be > clock.rect.x + clock.rect.width
    expect(button.rect.x + button.rect.width).to be_within(1).of(post_element.rect.x + post_element.rect.width)
    expect(button.rect.y + (button.rect.height / 2)).to be_within(3).of(clock.rect.y + (clock.rect.height / 2))

    button.click

    pressed = post_element.find_button(show_original)
    expect(pressed['data-showing-translation']).to eq('true')
    expect(pressed.text).to eq('')
    expect(pressed).to have_css('i.bi-translate')
    expect(pressed.style('background-color')['background-color']).not_to eq(clock.style('background-color')['background-color'])

    pressed.click

    expect(post_element.find_button(translate)['data-showing-translation']).to eq('false')
  end

  it 'shows a kept translation after the page was loaded again, without a request and without the model' do
    first_post.keep_translation!(language: 'de', text: "Hallo Ben, danke.\n\nIch lese mich zuerst ein.")
    open_conversation
    point_at

    within(post_element) do
      # The page opens with what was written.
      expect(original).to be_visible
      expect(translation).not_to be_visible
      # Nothing goes anywhere: the link names no provider.
      expect(find_button(translate)[:title]).to eq(sentence('components.translate.action', language: 'Deutsch'))

      count_requests
      click_button translate

      expect(page).to have_button(show_original)
      expect(translation).to be_visible
      expect(translation).to have_css('p', count: 2)
      expect(translation).to have_css('p', text: 'Ich lese mich zuerst ein.', exact_text: true)
      expect(original).not_to be_visible
    end
    expect(requests_sent).to eq(0)
    expect(sent_to_model).to be_empty
  end

  describe 'a translation with markup in it' do
    let(:model_answer) { ->(*) { %(<img src=x onerror="window.__ran = true"> <b>fett</b>\n<script>window.__ran = true</script>) } }

    it 'is drawn as text: no element of it, and nothing of it runs' do
      open_conversation
      point_at

      within(post_element) do
        click_button translate

        expect(page).to have_button(show_original)
        expect(translation).to be_visible
        expect(translation).to have_text('<img src=x onerror="window.__ran = true"> <b>fett</b>')
        expect(translation).to have_text('<script>window.__ran = true</script>')
        expect(translation).to have_no_css('img, b, script', visible: :all)
        expect(translation).to have_css('p br', visible: :all, count: 1)
      end
      expect(page.evaluate_script('window.__ran === true')).to be(false)

      # The same from the page, once it is kept.
      visit organisation_conversation_path(organisation, conversation)
      wait_for_translate_link
      point_at
      within(post_element) do
        click_button translate

        expect(translation).to have_text('<b>fett</b>')
        expect(translation).to have_no_css('img, b, script', visible: :all)
      end
      expect(page.evaluate_script('window.__ran === true')).to be(false)
    end
  end

  it 'says why under the message when the translation fails, keeps the original and can be asked again' do
    failing = true
    allow(provider).to receive(:chat) do |messages:, **|
      raise Lalabase::Llm::Provider::Error, 'down' if failing

      { content: "[German] #{messages.last.fetch(:content)}", stop_reason: 'stop', model_used: 'small-model', token_usage: {} }
    end
    open_conversation
    point_at

    within(post_element) do
      click_button translate

      expect(page).to have_css('[data-conversation-translation="error"]', text: sentence('services.translations.failed'))
      expect(page).to have_button(translate)
      # The button says again where the text goes: the next click sends it there.
      expect(find_button(translate)[:title]).to include(AiCredential.provider_display_names.fetch('openai'))
      expect(find_button(translate)).to have_css('i.bi-translate')
      expect(original).to be_visible
      expect(translation).not_to be_visible
      expect(page).to have_no_text(translated_mark)

      failing = false
      click_button translate

      expect(page).to have_button(show_original)
      expect(translation).to be_visible
      expect(page).to have_no_css('[data-conversation-translation="error"]')
    end
    expect(kept).to eq('de' => "[German] #{message}")
  end

  it 'offers nothing at the own message, and the link at a message that arrives with a reply\'s answer' do
    open_conversation(ada)
    Actors::PostToConversation.call(conversation: conversation, current_user: ben, seen_up_to: nil,
                                    params: { body: 'Good morning Ada, this is written in English as well.' })
    find('#conversation_newer a').click

    # Ada reads German too (the default), and wrote the first message herself.
    expect(post_element).to have_no_button(translate, visible: :all)
    answer = ConversationPost.where(conversation_id: conversation.id).in_order.last
    point_at(post_of(answer))
    within("#conversation_post_#{answer.id}") do
      click_button translate

      expect(page).to have_css('[data-conversation-translation="translation"]', text: '[German] Good morning Ada')
    end
  end

  it 'restores an actionable button in a Turbo history snapshot' do
    open_conversation
    point_at
    page.execute_script(<<~JS)
      const realFetch = window.fetch
      window.fetch = (...args) => {
        if (!String(args[0]).endsWith("/translation")) return realFetch(...args)
        window.fetch = realFetch
        return new Promise((_resolve, reject) => {
          args[1].signal.addEventListener("abort", () => reject(new DOMException("Aborted", "AbortError")))
        })
      }
      document.querySelector("[data-conversation-post]").dataset.reviewSnapshot = "original"
    JS
    within(post_element) { click_button translate }
    expect(post_element).to have_css('button[aria-busy="true"]')
    # While the answer is on its way the button says so, and its sign turns.
    waiting = post_element.find_button(sentence('components.translate.busy'))
    expect(waiting).to have_css('i.bi-arrow-repeat')
    expect(waiting).to have_no_css('i.bi-translate')
    expect(waiting.text).to eq('')
    page.execute_script('window.Turbo.visit(arguments[0])', organisation_conversations_path(organisation))
    expect(page).to have_current_path(organisation_conversations_path(organisation), ignore_query: true)
    expect(page).to have_no_css('[data-review-snapshot]')
    page.go_back
    expect(page).to have_css('[data-review-snapshot="original"]')
    wait_for_translate_link
    point_at
    expect(post_element).to have_no_css('button[data-busy="true"]', visible: :all)
    expect(post_element.find_button(translate)[:title]).to include(AiCredential.provider_display_names.fetch('openai'))
    within(post_element) { click_button translate }
    expect(translation).to have_text('[German]')
  end

  it 'labels a fresh translation with the actual response language' do
    open_conversation
    ben.update!(language_preference: 'en')
    point_at
    within(post_element) { click_button translate }
    expect(translation).to have_text('[English]')
    expect(translation[:lang]).to eq('en')
    expect(post_element).to have_text(sentence('components.translate.translated', language: 'Englisch', locale: :de))
  end

  it 'names the current provider on a newly loaded eligible post' do
    organisation.update!(ai_enabled: false)
    open_conversation
    expect(post_element).to have_no_css('[data-conversation-translate-target="link"]', visible: :all)
    organisation.update!(ai_enabled: true)
    new_post = Actors::PostToConversation.call(conversation: conversation, current_user: ada, params: { body: 'Please send the updated meeting agenda before lunch tomorrow.' }).resource
    find('#conversation_newer a').click
    expect(page).to have_css("#conversation_post_#{new_post.id}")
    new_row = post_of(new_post)
    point_at(new_row)
    link = new_row.find('button[data-conversation-translate-target="link"]')
    header = link[:title]
    link.click
    expect(new_row).to have_css('[data-conversation-translation="translation"]', text: '[German]')
    expect(header).to include(AiCredential.provider_display_names.fetch('openai'))
  end

  describe 'with a mouse' do
    let!(:second_post) do
      Actors::PostToConversation.call(conversation: conversation, current_user: ada, seen_up_to: nil,
                                      params: { body: 'One more thing, the meeting on Friday is cancelled for everybody.' }).resource
    end

    it 'shows the link only at the message the pointer is on, one at a time' do
      open_conversation

      # Both messages have one, and neither shows it.
      expect(page).to have_button(translate, visible: :all, count: 2)
      expect(page).to have_no_button(translate)

      point_at(post_element)
      expect(post_element).to have_button(translate)
      expect(post_of(second_post)).to have_no_button(translate)
      expect(post_of(second_post)).to have_no_css('[data-conversation-translation="recipient"]')

      point_at(post_of(second_post))
      expect(post_of(second_post)).to have_button(translate)
      expect(post_element).to have_no_button(translate)

      point_away
      expect(page).to have_no_button(translate)
      expect(page).to have_button(translate, visible: :all, count: 2)
    end

    # The sentence that names the provider is the button's: the message shows
    # the button, the button shows the sentence.
    it 'names where the text goes only while the pointer is on the link' do
      open_conversation
      recipient = '[data-conversation-translation="recipient"]'
      provider_name = AiCredential.provider_display_names.fetch('openai')

      point_at(post_element)
      expect(post_element).to have_button(translate)
      expect(post_element).to have_no_css(recipient)
      expect(post_element).to have_css(recipient, visible: :all, text: provider_name)

      post_element.find_button(translate).hover
      expect(post_element).to have_css(recipient, text: provider_name)
      expect(post_of(second_post)).to have_no_css(recipient)

      post_element.find('[data-conversation-post-body]').hover
      expect(post_element).to have_button(translate)
      expect(post_element).to have_no_css(recipient)
    end

    it 'keeps the way back at a translated message wherever the pointer is, and hides the link again with the original' do
      open_conversation
      point_at
      within(post_element) { click_button translate }
      expect(post_element).to have_button(show_original)

      point_away
      expect(post_element).to have_button(show_original)
      expect(post_element).to have_text(translated_mark)
      # The other message is still quiet.
      expect(post_of(second_post)).to have_no_button(translate)

      within(post_element) { click_button show_original }
      expect(post_element).to have_button(translate)
      point_away
      expect(post_element).to have_no_button(translate)
      expect(post_element).to have_button(translate, visible: :all)
    end

    it 'shows the link to the keyboard: the message the focus is on shows its link' do
      open_conversation
      expect(page).to have_no_button(translate)
      link = post_element.find_button(translate, visible: :all)

      40.times do
        break if page.evaluate_script('document.activeElement === arguments[0]', link)

        page.driver.browser.action.send_keys(:tab).perform
      end

      expect(page.evaluate_script('document.activeElement === arguments[0]', link)).to be(true)
      expect(post_element).to have_button(translate)
      expect(post_element).to have_css('[data-conversation-translation="recipient"]', text: AiCredential.provider_display_names.fetch('openai'))
      expect(post_of(second_post)).to have_no_button(translate)

      page.driver.browser.action.send_keys(:enter).perform
      expect(post_element).to have_button(show_original)
      expect(translation).to be_visible
    end
  end

  describe 'on a phone' do
    before do
      page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                            deviceScaleFactor: 1, mobile: true)
      page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: true, maxTouchPoints: 1)
    end

    # The browser outlives the example: without this every later spec runs on a phone.
    after do
      page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
      page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: false)
    end

    # A finger has no hover: nothing is hidden where nothing can point.
    it 'shows the link without a pointer on the message' do
      open_conversation

      expect(page.evaluate_script("matchMedia('(hover: hover) and (pointer: fine)').matches")).to be(false)
      expect(post_element).to have_button(translate)
      expect(post_element).to have_css('[data-conversation-translation="recipient"]', text: AiCredential.provider_display_names.fetch('openai'))
    end
  end

  it 'works in a narrow window' do
    page.driver.browser.manage.window.resize_to(390, 844)
    open_conversation
    point_at

    within(post_element) do
      click_button translate

      expect(page).to have_button(show_original)
      expect(translation).to be_visible
      expect(translation).to have_text('[German] Hello Ben')
      expect(original).not_to be_visible

      click_button show_original

      expect(page).to have_button(translate)
      expect(original).to be_visible
    end
  end
end
