# frozen_string_literal: true

require 'rails_helper'

# The door behind the translate button: POST /org/:organisation_id/translations.
# A draft and a target language come in, the translation goes back as JSON. The
# rule of the text is Translations::Draft's (spec/services/translations/draft_spec.rb);
# here: who may ask, what each refusal answers, that nothing is stored, and that
# one person cannot ask without end.
#
# The model is stubbed at the routing seam, for the key of this feature only.
# Every text and person here is invented.
RSpec.describe 'Organisations::Translations', :ci_guard, type: :request do
  let(:organisation) { create(:organisation, ai_enabled: true) }
  let(:member) { member_of(organisation) }
  let(:translations_path) { organisation_translations_path(organisation) }
  let(:provider) do
    instance_double(Lalabase::Llm::OpenAiProvider, billing_credential: nil, provider_name: 'openai')
  end
  # Every chat call the provider got.
  let(:chat_calls) { [] }
  let(:draft) { "Hallo Bert,\n\ndie Lieferung kommt am Dienstag." }
  let(:translation) { "Hello Bert,\n\nthe delivery arrives on Tuesday." }
  let(:described_statuses) { Translations::Draft::STATUSES }

  def member_of(target, active: true)
    user = create(:user)
    ActsAsTenant.with_tenant(target) do
      role = create(:role, title: "Role #{SecureRandom.hex(4)}", organisation: target)
      create(:membership, user: user, organisation: target, role: role, active: active)
    end
    user
  end

  def ai_usable
    allow_any_instance_of(Organisation).to receive(:has_valid_ai_configuration?).and_return(true)
    allow(Lalabase::Llm::Factory).to receive(:for_feature).with(:draft_translation, organisation).and_return(provider)
    allow(Lalabase::Llm::UsageTracking).to receive(:record)
    allow(provider).to receive(:chat) do |**arguments|
      chat_calls << arguments
      { content: translation, stop_reason: 'stop', model_used: 'small-model', token_usage: { total_tokens: 70 } }
    end
  end

  # As the page asks: a JSON body, a JSON answer.
  def translate(text: draft, target: 'en', path: translations_path)
    post path, params: { text: text, target: target }, as: :json, headers: { 'Accept' => 'application/json' }
  end

  def answer
    response.parsed_body
  end

  # The sentence a refusal is compared with. It has to exist: two missing
  # translations are equal as well.
  def sentence(key, **options)
    I18n.t(key, **options, raise: true)
  end

  # What a translation could leave behind if it stored anything.
  def stored_rows
    ActsAsTenant.without_tenant do
      [Post.count, ConversationPost.count, Activity.count, Notification.count, ActionText::RichText.count]
    end
  end

  before { ai_usable }

  describe 'a translation' do
    before { sign_in member }

    it 'answers the translation and nothing else' do
      translate

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => translation)
    end

    it 'hands the model the draft as it was sent and the language that was asked for' do
      translate(target: 'fr')

      messages = chat_calls.sole.fetch(:messages)
      expect(messages.last).to eq(role: 'user', content: draft)
      expect(messages.first.fetch(:content)).to include('Translate it into French.')
    end

    it 'takes the fields of a form as well' do
      post translations_path, params: { text: draft, target: 'en' }, headers: { 'Accept' => 'application/json' }

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => translation)
    end

    it 'stores nothing' do
      expect { translate }.not_to(change { stored_rows })
    end

    it 'books the call for the person who asked' do
      translate

      expect(Lalabase::Llm::UsageTracking).to have_received(:record).once.with(
        hash_including(organisation: organisation, user: member, call_type: 'draft_translation', action: 'translation')
      )
    end
  end

  describe 'who may ask' do
    def expect_no_model_asked
      expect(Lalabase::Llm::Factory).not_to have_received(:for_feature)
      expect(chat_calls).to be_empty
    end

    it 'asks somebody without a session to sign in' do
      translate

      expect(response).to have_http_status(:unauthorized)
      expect_no_model_asked
    end

    # The answer every page of an organisation gives somebody who does not belong
    # to it: the picker for a member of another one, 404 for a person without any.
    it 'sends a member of another organisation to the picker' do
      sign_in member_of(create(:organisation, ai_enabled: true))

      translate

      expect(response).to redirect_to(select_organisation_path)
      expect_no_model_asked
    end

    it 'answers a person without any organisation 404' do
      sign_in create(:user)

      translate

      expect(response).to have_http_status(:not_found)
      expect_no_model_asked
    end

    it 'turns a deactivated member away' do
      sign_in member_of(organisation, active: false)

      translate

      expect(response).to redirect_to(select_organisation_path)
      expect_no_model_asked
    end

    it 'spends the AI of the organisation in the address, never of another one the person belongs to' do
      other = create(:organisation, ai_enabled: true)
      both = member_of(organisation)
      ActsAsTenant.with_tenant(other) do
        create(:membership, user: both, organisation: other, active: true,
                            role: create(:role, title: "Role #{SecureRandom.hex(4)}", organisation: other))
      end
      sign_in both

      translate

      expect(Lalabase::Llm::Factory).to have_received(:for_feature).with(:draft_translation, organisation).once
      expect(Lalabase::Llm::UsageTracking).to have_received(:record).with(hash_including(organisation: organisation))
    end
  end

  describe 'what it refuses of the request' do
    before { sign_in member }

    def expect_refusal(code, sentence)
      expect(response).to have_http_status(:unprocessable_content)
      expect(answer).to eq('error' => sentence, 'code' => code)
      expect(chat_calls).to be_empty
    end

    it 'refuses an empty field' do
      translate(text: " \n ")

      expect_refusal('blank', sentence('services.translations.blank'))
    end

    it 'refuses a text over the cap and names the cap' do
      translate(text: 'a' * (Translations::Draft::MAX_CHARS + 1))

      expect_refusal('too_long', sentence('services.translations.too_long', max: '6.000'))
    end

    it 'refuses a language that is not on the list' do
      translate(target: 'tlh')

      expect_refusal('unknown_language', sentence('services.translations.unknown_language'))
    end

    it 'refuses a request without a language' do
      post translations_path, params: { text: draft }, as: :json, headers: { 'Accept' => 'application/json' }

      expect_refusal('unknown_language', sentence('services.translations.unknown_language'))
    end

    { 'a list' => %w[Hallo Bert], 'an object' => { 'a' => 'b' }, 'nothing' => nil }.each do |what, text|
      it "refuses what is no text: #{what}" do
        translate(text: text)

        expect_refusal('invalid_text', sentence('services.translations.invalid_text'))
      end
    end

    it 'words a refusal in the language of the person who asked' do
      member.update!(language_preference: 'en')

      translate(text: '')

      expect(answer.fetch('error')).to eq(sentence('services.translations.blank', locale: :en))
    end
  end

  describe 'where AI cannot translate' do
    before { sign_in member }

    it 'answers 403 with the sentence every AI surface says, and asks no model' do
      organisation.update!(ai_enabled: false)

      translate

      expect(response).to have_http_status(:forbidden)
      expect(answer).to eq('error' => sentence('shared.ai.disabled_member_hint'), 'code' => 'unavailable')
      expect(Lalabase::Llm::Factory).not_to have_received(:for_feature)
    end

    it 'answers 403 where AI is on and no access is set up' do
      allow_any_instance_of(Organisation).to receive(:has_valid_ai_configuration?).and_return(false)

      translate

      expect(response).to have_http_status(:forbidden)
      expect(answer.fetch('code')).to eq('unavailable')
      expect(answer.fetch('error')).to be_present
      expect(chat_calls).to be_empty
    end

    it 'answers 429 with the quota sentence once the month is spent' do
      allow(provider).to receive(:chat).and_raise(Lalabase::Llm::QuotaExceededError)

      translate

      expect(response).to have_http_status(:too_many_requests)
      expect(answer).to eq('error' => sentence('shared.ai.quota_exhausted_member_hint'), 'code' => 'quota_exceeded')
    end

    it 'answers 503 when the model fails, and repeats nothing of its error' do
      allow(provider).to receive(:chat).and_raise(Lalabase::Llm::Provider::Error, "echo: #{draft}")

      translate

      expect(response).to have_http_status(:service_unavailable)
      expect(answer).to eq('error' => sentence('services.translations.failed'), 'code' => 'failed')
      expect(response.body).not_to include('Lieferung')
    end

    it 'answers 503 for half a translation' do
      allow(provider).to receive(:chat).and_return(
        { content: 'Hello Bert, the deliv', stop_reason: 'length', model_used: 'small-model', token_usage: {} }
      )

      translate

      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).not_to include('Hello Bert')
    end
  end

  # The door writes nothing, but every request spends the organisation's AI: a
  # page of another site must not be able to ask in a member's name. The test
  # environment switches the check off, so it is switched on here.
  describe 'the page token' do
    around do |example|
      was = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = was
    end

    before { sign_in member }

    it 'refuses a request without it and asks no model' do
      translate

      expect(response).not_to be_successful
      expect(chat_calls).to be_empty
    end

    it 'takes a request with the token of a page of this session' do
      get select_organisation_path
      token = response.body[/<meta name="csrf-token" content="([^"]+)"/, 1]
      expect(token).to be_present

      post translations_path, params: { text: draft, target: 'en' }, as: :json,
                              headers: { 'Accept' => 'application/json', 'X-CSRF-Token' => token }

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => translation)
    end
  end

  it 'has a sentence in both languages for everything it refuses itself, and for the brake' do
    own = described_statuses - %i[ok unavailable quota_exceeded] + %i[throttled]

    %i[de en].each do |locale|
      own.each { |status| expect(sentence("services.translations.#{status}", locale: locale, max: '6.000')).to be_present }
    end
  end

  # Gate and routing read ONE row. Every chat row answers the same today, so a
  # door keyed to another row is invisible until exactly one row says no.
  describe 'the feature key' do
    before { sign_in member }

    def refuse_only(feature_key)
      allow(Lalabase::Llm::FeatureRegistry).to receive(:resolve).and_call_original
      allow(Lalabase::Llm::FeatureRegistry).to receive(:resolve).with(feature_key, anything).and_return(
        Lalabase::Llm::FeatureRegistry::Availability.new(available: false, reason: :no_credential)
      )
    end

    it 'is shut when its own row says no' do
      refuse_only(:draft_translation)

      translate

      expect(response).to have_http_status(:forbidden)
      expect(chat_calls).to be_empty
    end

    it 'stays open when a foreign row says no' do
      refuse_only(:ticket_summary)

      translate

      expect(response).to have_http_status(:ok)
    end
  end

  # The door stores nothing and can be asked again and again, each time for a
  # model call: Rack::Attack bounds it per person. The real middleware with a
  # counting store (the test default never counts).
  describe 'the brake (rack_attack translations/user)' do
    include ActiveSupport::Testing::TimeHelpers

    let(:limit) { Rack::Attack::TRANSLATIONS_LIMIT }

    around do |example|
      enabled_was = Rack::Attack.enabled
      store_was = Rack::Attack.cache.store
      Rack::Attack.enabled = true
      Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
      # One window of the counter: Rack::Attack counts per period of the clock
      # (Time.now.to_i / period), and a burst that runs past the end of a minute
      # lands in two buckets, so the request over the limit is let through.
      travel_to(Time.current) { example.run }
      Prosopite.resume
      Rack::Attack.cache.store = store_was
      Rack::Attack.enabled = enabled_was
    end

    # Separate requests repeat the same lookups; that is no N+1 of a page. Paused
    # in the example: the scan of every example starts after the around hook.
    before { Prosopite.pause }

    # The 429 of the brake, not the door's own for a spent quota (that one is JSON).
    def throttled?
      response.status == 429 && response.media_type != 'application/json'
    end

    it 'lets a person ask the limit in a minute and stops the next one, per person' do
      sign_in member
      limit.times { translate }
      expect(response).to have_http_status(:ok)

      translate
      expect(throttled?).to be(true)
      expect(chat_calls.size).to eq(limit)

      sign_in member_of(organisation)
      translate
      expect(response).to have_http_status(:ok)
    end

    it 'counts a refused request as well' do
      sign_in member
      limit.times { translate(text: '') }
      expect(response).to have_http_status(:unprocessable_content)

      translate
      expect(throttled?).to be(true)
    end

    it 'counts the address with a format behind it in the same bucket' do
      sign_in member
      limit.times { translate(path: organisation_translations_path(organisation, format: :json)) }

      translate
      expect(throttled?).to be(true)
    end

    it 'counts somebody without a session by address' do
      limit.times { translate }
      expect(throttled?).to be(false)

      translate
      expect(throttled?).to be(true)
    end
  end
end
