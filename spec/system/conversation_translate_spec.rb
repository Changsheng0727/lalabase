# frozen_string_literal: true

require 'rails_helper'

# The translate button of the two fields somebody writes a message in, with a
# real browser and real clicks: the reply field of a conversation and the form
# that starts one.
#
# What the browser adds to the request spec of the door
# (spec/requests/organisations/translations_spec.rb):
# * the translation lands IN the field, and "restore" gives the original back;
# * a second language translates what was written, not the translation;
# * Enter does not send while the answer is on its way;
# * where the AI of the organisation cannot translate, the button is there all
#   the same, sends nothing and says why, with the way to the AI area for
#   somebody who may open it and without it for everybody else.
#
# The model is stubbed at the routing seam and answers "[<language>] <text>",
# so the field shows what was sent and into which language. Every text and
# person here is invented.
RSpec.describe 'Translating a message before it is sent', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH', ai_enabled: true) }
  let(:admin_role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:member_role) { create(:role, organisation: organisation, title: 'Mitarbeit') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:provider) do
    instance_double(Lalabase::Llm::OpenAiProvider, billing_credential: nil, provider_name: 'openai')
  end
  # Every text the model was handed, in order.
  let(:sent_to_model) { [] }
  # The button carries no word: it is known by its name, which says the language.
  let(:button) { translate_into('Englisch') }
  let(:restore) { sentence('components.translate.restore') }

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
      sleep(model_delay)
      language = messages.first.fetch(:content)[/Translate it into (\w+)\./, 1]
      { content: "[#{language}] #{text}", stop_reason: 'stop', model_used: 'small-model', token_usage: {} }
    end
    page.driver.browser.manage.window.resize_to(1400, 900)
    # The language chosen last is kept by the browser; every example starts without one.
    visit '/up'
    page.execute_script('window.localStorage.clear()')
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  let(:model_delay) { 0 }

  def start_conversation(author:, recipients:, body:)
    result = Actors::StartConversation.call(organisation: organisation, current_user: author,
                                            params: { body: body, recipient_ids: recipients.map(&:id) })
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  # A text of the page. It has to exist: a missing translation is a text as well.
  def sentence(key, **options) = I18n.t(key, **options, raise: true)

  # The field holds this text: a matcher that waits, the answer comes by itself.
  def expect_reply(text) = expect(page).to(have_field('conversation_reply', with: text))

  def posts_of(conversation) = ConversationPost.where(conversation_id: conversation.id).in_order.to_a
  def reply = find_by_id('conversation_reply')
  def translate_line = find('[data-neo-translate-target="line"]')
  def translate_into(language) = sentence('components.translate.action', language: language)
  def language_code = find('[data-neo-translate-target="language"]')

  def choose_language(label)
    find('[data-neo-translate-target="trigger"]').click
    find('[role="menuitemradio"]', text: label).click
  end

  describe 'in the reply field' do
    let!(:conversation) { start_conversation(author: ben, recipients: [ada], body: 'Hello Ada') }

    before do
      sign_in ada
      visit organisation_conversation_path(organisation, conversation)
      expect(page).to have_css('#conversation_reply')
    end

    it 'says where the text would go, translates in place, restores, and sends what stands in the field' do
      expect(translate_line).to have_text(AiCredential.provider_display_names.fetch('openai'))

      reply.set('Guten Morgen Ben')
      click_button button

      expect_reply('[English] Guten Morgen Ben')
      expect(translate_line).to have_text(sentence('components.translate.translated', language: 'Englisch'))

      click_button restore
      expect_reply('Guten Morgen Ben')
      expect(translate_line).to have_no_button(restore)

      click_button button
      expect_reply('[English] Guten Morgen Ben')
      reply.send_keys(:enter)

      expect(page).to have_css('[data-conversation-post-body]', text: '[English] Guten Morgen Ben')
      expect(posts_of(conversation).last.plain_text_version).to eq('[English] Guten Morgen Ben')
      expect(sent_to_model).to eq(['Guten Morgen Ben', 'Guten Morgen Ben'])
    end

    it 'translates what was written into a second language, not the translation, and keeps the language' do
      reply.set('Guten Morgen Ben')
      click_button button
      expect_reply('[English] Guten Morgen Ben')

      choose_language('Französisch')

      expect_reply('[French] Guten Morgen Ben')
      expect(sent_to_model).to eq(['Guten Morgen Ben', 'Guten Morgen Ben'])
      expect(language_code).to have_text('FR')

      # A changed translation is translated as it stands, and that is what comes back.
      reply.set('Bonjour Ben, merci')
      click_button translate_into('Französisch')
      expect_reply('[French] Bonjour Ben, merci')
      click_button restore
      expect_reply('Bonjour Ben, merci')

      # The next field starts with the language chosen last.
      visit organisation_conversation_path(organisation, conversation)
      expect(language_code).to have_text('FR')
      expect(page).to have_button(translate_into('Französisch'))
    end

    it 'says so instead of asking the model for an empty field' do
      click_button button

      expect(translate_line).to have_text(sentence('services.translations.blank'))
      expect(sent_to_model).to be_empty
    end

    it 'shows the reason of a refusal and leaves the text alone' do
      allow(provider).to receive(:chat).and_raise(Lalabase::Llm::Provider::Error, 'down')
      reply.set('Guten Morgen Ben')

      click_button button

      expect(translate_line).to have_text(sentence('services.translations.failed'))
      expect_reply('Guten Morgen Ben')
      expect(reply).not_to be_readonly
    end

    context 'while the answer is on its way' do
      let(:model_delay) { 1.5 }

      it 'does not send on Enter' do
        reply.set('Guten Morgen Ben')
        click_button button
        expect(translate_line).to have_text(sentence('components.translate.busy'))

        reply.send_keys(:enter)

        expect(page).to have_field('conversation_reply', with: '[English] Guten Morgen Ben', wait: 10)
        expect(posts_of(conversation).map(&:plain_text_version)).to eq(['Hello Ada'])
      end
    end
  end

  describe 'in the form that starts a conversation' do
    it 'translates the message and starts the conversation with the translation' do
      sign_in ada
      visit new_organisation_conversation_path(organisation)
      check 'Ben Leser'
      fill_in sentence('views.organisations.conversations.new.body'), with: "Guten Morgen Ben,\nbis morgen."

      click_button button

      expect(page).to have_field('conversation_body', with: "[English] Guten Morgen Ben,\nbis morgen.")
      click_button sentence('views.organisations.conversations.new.submit')

      expect(page).to have_css('[data-conversation-post-body]', text: '[English] Guten Morgen Ben,')
      expect(sent_to_model).to eq(["Guten Morgen Ben,\nbis morgen."])
    end
  end

  describe 'where the AI of the organisation is off' do
    let!(:conversation) { start_conversation(author: ben, recipients: [ada], body: 'Hello Ada') }
    let(:notice) { '[data-neo-translate-target="notice"]' }

    before { organisation.update!(ai_enabled: false) }

    def open_reply_field_as(user)
      sign_in user
      visit organisation_conversation_path(organisation, conversation)
      reply.set('Guten Morgen')
    end

    it 'keeps the button, sends nothing, and tells an admin what it is, why it is off and where to switch it on' do
      open_reply_field_as(ada)
      expect(translate_line).to have_no_text(AiCredential.provider_display_names.fetch('openai'))

      click_button button

      within(notice) do
        expect(page).to have_text(sentence('shared.ai.features.draft_translation'))
        expect(page).to have_text(sentence('components.translate.unavailable.intro'))
        expect(page).to have_text(sentence('shared.ai.disabled_member_hint'))
        expect(page).to have_link(sentence('components.translate.unavailable.link'),
                                  href: organisation_ai_overview_path(organisation))
      end
      expect_reply('Guten Morgen')
      expect(sent_to_model).to be_empty
      expect(Lalabase::Llm::Factory).not_to have_received(:for_feature)

      # A second click puts the notice away again.
      click_button button
      expect(page).to have_no_css("#{notice} *")
    end

    # The reply field stands at the foot of the page, and the notice opens below it.
    it 'brings the notice into view on a short window' do
      page.driver.browser.manage.window.resize_to(1280, 620)
      open_reply_field_as(ada)

      click_button button

      expect(page).to have_css("#{notice} a")
      in_view = page.evaluate_script(<<~JS)
        (() => {
          const box = document.querySelector('#{notice}').getBoundingClientRect()
          return box.top >= 0 && box.bottom <= window.innerHeight
        })()
      JS
      expect(in_view).to be(true)
    end

    it 'tells a member the same without the way to an area they cannot open' do
      open_reply_field_as(ben)

      click_button button

      within(notice) do
        expect(page).to have_text(sentence('components.translate.unavailable.intro'))
        expect(page).to have_text(sentence('shared.ai.disabled_member_hint'))
        expect(page).to have_no_link(sentence('components.translate.unavailable.link'))
      end
      expect(sent_to_model).to be_empty
    end
  end
end
