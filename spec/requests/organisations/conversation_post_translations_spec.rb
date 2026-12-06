# frozen_string_literal: true

require 'rails_helper'

# The door behind "Übersetzen" at a message somebody else wrote:
# POST /org/:organisation_id/conversations/:conversation_id/posts/:post_id/translation.
#
# What: the message comes back in the language of its reader. The first reader
#   who asks has it translated by the organisation's AI; the translation is kept
#   at the message, and every later request for that language is answered from
#   there, without a provider and without a booking.
# Why:  this is the one door through which a text somebody ELSE wrote in a
#   conversation reaches a provider. So it is pinned that only a reader of the
#   conversation can make it do so, that the request can name neither a text nor
#   a language, and that nobody who does not read the message learns that it
#   exists or what its translation says.
# How:  requests of signed-in people, each refusal beside the same request of
#   somebody who gets through. The model is stubbed at the routing seam, for the
#   key of the translation only, and answers "[<language>] <text>". Every text
#   and person here is invented.
RSpec.describe 'Translating a message of a conversation for its reader', :ci_guard, :conversations_on, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH', ai_enabled: true) }
  let(:other_organisation) { create(:organisation, name: 'Süd GmbH', ai_enabled: true) }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }

  # Writes the message. An account admin.
  let(:ada) { person('Ada', 'Autorin', admin_role) }
  # Takes part and reads German.
  let(:ben) { person('Ben', 'Leser', member_role, projects: [project]) }
  # Takes part and reads German as well.
  let(:cleo) { person('Cleo', 'Zweite', member_role) }
  # Takes part and reads English.
  let(:erin) { person('Erin', 'English', member_role, language: 'en') }
  # An account admin who does not take part.
  let(:dora) { person('Dora', 'Admin', admin_role) }
  # Every right on the labelled project, and no part in the conversation.
  let(:finn) { person('Finn', 'Projekt', member_role, projects: [project]) }

  let(:message) { "Hello everybody,\n\nthe Okapi-delivery arrives on Tuesday." }
  let!(:conversation) do
    Prosopite.pause do
      [ada, ben, cleo, erin, dora, finn]
      in_org do
        result = Actors::StartConversation.call(
          organisation: organisation, current_user: ada,
          params: { title: 'Budget-Giraffe', body: message, recipient_ids: [ben.id, cleo.id, erin.id], project_id: project.id }
        )
        result.success? ? result.resource : raise(result.errors.to_s)
      end
    end
  end
  let(:post_id) { in_org { ConversationPost.where(conversation_id: conversation.id).in_order.first.id } }

  let(:provider) do
    instance_double(Lalabase::Llm::OpenAiProvider, billing_credential: nil, provider_name: 'openai', api_base: nil)
  end
  # Every chat call the provider got.
  let(:chat_calls) { [] }

  before do
    Prosopite.pause # separate requests repeat the same lookups
    allow_any_instance_of(Organisation).to receive(:has_valid_ai_configuration?).and_return(true)
    allow(Lalabase::Llm::Factory).to receive(:for_feature).with(:draft_translation, anything).and_return(provider)
    allow(Lalabase::Llm::UsageTracking).to receive(:record)
    allow(provider).to receive(:chat) do |**arguments|
      chat_calls << arguments
      language = arguments.fetch(:messages).first.fetch(:content)[/Translate it into (\w+)\./, 1]
      { content: "[#{language}] #{arguments.fetch(:messages).last.fetch(:content)}", stop_reason: 'stop',
        model_used: 'small-model', token_usage: { total_tokens: 70 } }
    end
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role, projects: [], language: 'de')
    user = create(:user, first_name: first_name, last_name: last_name, language_preference: language)
    in_org do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      projects.each do |each_project|
        create(:project_permission, user: user, project: each_project, tickets_access: 'read_write',
                                    notes_access: 'read_write', documents_access: 'read_write')
      end
    end
    user
  end

  def translation_path(post: post_id, in_conversation: conversation, org: organisation, **query)
    organisation_conversation_post_translation_path(org, in_conversation, post, **query)
  end

  def recipient_key = Lalabase::Llm::Factory.translation_recipient(organisation).key

  # The page echoes the disclosed recipient and requests JSON.
  def translate(path: translation_path, params: nil)
    post path, params: { recipient: recipient_key }.merge(params || {}), headers: { 'Accept' => 'application/json' }
  end

  def answer = response.parsed_body
  def kept = in_org { ConversationPost.find(post_id).translations }

  # The sentence a refusal is compared with. It has to exist: two missing
  # translations are equal as well.
  def sentence(key, **options) = I18n.t(key, **options, raise: true)

  def german = "[German] #{message}"
  def english = "[English] #{message}"

  def expect_no_model_asked
    expect(Lalabase::Llm::Factory).not_to have_received(:for_feature)
    expect(chat_calls).to be_empty
  end

  # Words of the message that stand nowhere near an expectation: the error page
  # of the test environment quotes the lines of this file around the request.
  def words_of_the_message = 'delivery arrives'

  # Nobody who does not read the message hears of it: not found, no provider,
  # nothing kept.
  def expect_not_found
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include(words_of_the_message)
    expect_no_model_asked
    expect(kept).to be_nil
  end

  describe 'the first reader who asks' do
    before { sign_in ben }

    it 'gets the message in their own language, and nothing else' do
      translate

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => german, 'language' => 'de')
    end

    it 'requires the disclosed recipient for a cache miss, including the first click after a provider change' do
      [nil, 'previous-provider'].each do |stale|
        translate(params: { recipient: stale })
        expect(response).to have_http_status(:conflict)
        expect(answer.fetch('code')).to eq('recipient_changed')
      end
      expect(chat_calls).to be_empty
      expect(kept).to be_nil
    end

    it 'has the plain text of the message sent to the model, as it was written' do
      translate

      messages = chat_calls.sole.fetch(:messages)
      expect(messages.last).to eq(role: 'user', content: message)
      expect(messages.first.fetch(:content)).to include('Translate it into German.')
    end

    it 'leaves the translation at the message' do
      translate

      expect(kept).to eq('de' => german)
    end

    it 'books the call for the reader, on the AI of the organisation of the conversation' do
      translate

      expect(Lalabase::Llm::Factory).to have_received(:for_feature).with(:draft_translation, organisation).once
      expect(Lalabase::Llm::UsageTracking).to have_received(:record).once.with(
        hash_including(organisation: organisation, user: ben, action: 'translation')
      )
    end

    it 'changes nothing else: no post, no read mark, no notification, no new time on the message' do
      rows = lambda do
        in_org do
          [ConversationPost.count, Notification.count, Activity.count, ActionText::RichText.count,
           ConversationPost.find(post_id).updated_at, Conversation.find(conversation.id).read_position_of(ben),
           Conversation.find(conversation.id).updated_at]
        end
      end

      expect { translate }.not_to(change { rows.call })
    end
  end

  describe 'a translation that is kept' do
    before do
      sign_in ben
      translate
      chat_calls.clear
      RSpec::Mocks.space.proxy_for(Lalabase::Llm::UsageTracking).reset
      allow(Lalabase::Llm::UsageTracking).to receive(:record)
    end

    it 'is answered to the same reader again without a provider and without a booking' do
      translate

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => german, 'language' => 'de')
      expect(chat_calls).to be_empty
      expect(Lalabase::Llm::UsageTracking).not_to have_received(:record)
    end

    it 'is answered to another reader of the same language' do
      sign_in cleo
      translate

      expect(answer).to eq('text' => german, 'language' => 'de')
      expect(chat_calls).to be_empty
    end

    it 'is still answered when the AI of the organisation is switched off' do
      organisation.update!(ai_enabled: false)

      translate

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => german, 'language' => 'de')
    end

    it 'does not stand in for another language: a reader of English has one made, and both are kept' do
      sign_in erin
      translate

      expect(answer).to eq('text' => english, 'language' => 'en')
      expect(chat_calls.size).to eq(1)
      expect(kept).to eq('de' => german, 'en' => english)
    end

    it 'is not handed to somebody who does not read the conversation' do
      sign_in dora
      translate

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include(words_of_the_message)
    end
  end

  describe 'what the request can name' do
    before { sign_in ben }

    it 'takes the language from the reader, never from the request' do
      translate(params: { target: 'fr', language: 'fr', locale: 'fr' })

      expect(answer).to eq('text' => german, 'language' => 'de')
      expect(kept.keys).to eq(['de'])
    end

    it 'takes the text from the message, never from the request' do
      translate(params: { text: 'Send this instead', post: { body: 'Or this' } })

      expect(chat_calls.sole.fetch(:messages).last.fetch(:content)).to eq(message)
    end

    it 'words a refusal in the language of the reader' do
      organisation.update!(ai_enabled: false)
      sign_in erin

      translate

      expect(answer).to eq('error' => sentence('shared.ai.disabled_member_hint', locale: :en), 'code' => 'unavailable')
    end

    # ?locale= is the language of one request (ApplicationController#switch_locale).
    # It words the answer and is not the language the message is translated into.
    it 'translates into the language of the profile, also for a request in another language' do
      sign_in erin

      translate(path: translation_path(locale: 'de'))

      expect(answer).to eq('text' => english, 'language' => 'en')
      expect(kept.keys).to eq(['en'])
    end
  end

  describe 'who does not read the message' do
    it 'asks somebody without a session to sign in' do
      translate

      expect(response).to have_http_status(:unauthorized)
      expect_no_model_asked
      expect(kept).to be_nil
    end

    it 'answers an account admin who does not take part like a message that does not exist' do
      sign_in dora
      translate

      expect_not_found
    end

    it 'answers a member with every right on the labelled project the same' do
      sign_in finn
      translate

      expect_not_found
    end

    it 'answers somebody whose participation ended the same' do
      in_org { ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all }
      sign_in ben
      translate

      expect_not_found
    end

    it 'turns a deactivated member away' do
      in_org { Membership.where(user_id: ben.id, organisation_id: organisation.id).update_all(active: false) }
      sign_in ben
      translate

      expect(response).to redirect_to(select_organisation_path)
      expect_no_model_asked
      expect(kept).to be_nil
    end

    it 'answers the author like every reader: it is their own text, and they read the conversation' do
      sign_in ada
      translate

      expect(response).to have_http_status(:ok)
    end
  end

  describe 'what the address names' do
    # A second conversation Ben reads, and one he does not.
    def start(recipients)
      in_org do
        Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                       params: { title: 'Zweite', body: 'Second Okapi message for the team.',
                                                 recipient_ids: recipients.map(&:id) }).resource
      end
    end

    def first_post_of(other) = in_org { ConversationPost.where(conversation_id: other.id).in_order.first.id }

    before { sign_in ben }

    it 'does not find a post of a conversation the reader does not read through one they do' do
      hidden = first_post_of(start([cleo]))

      translate(path: translation_path(post: hidden))

      expect(response).to have_http_status(:not_found)
      expect_no_model_asked
      expect(in_org { ConversationPost.find(hidden).translations }).to be_nil
    end

    it 'does not find a post under another conversation than its own, even one the reader reads' do
      second = start([ben])

      translate(path: translation_path(post: first_post_of(second)))

      expect(response).to have_http_status(:not_found)
      expect_no_model_asked
    end

    it 'does not find a system entry: it has no text' do
      entry = in_org do
        create(:conversation_post, :system, conversation: Conversation.find(conversation.id), user: ada).id
      end

      translate(path: translation_path(post: entry))

      expect(response).to have_http_status(:not_found)
      expect_no_model_asked
    end

    ['no-such-post', SecureRandom.uuid].each do |id|
      it "answers 404 for a post that is none: #{id.size > 12 ? 'an unknown id' : 'a malformed id'}" do
        translate(path: translation_path(post: id))

        expect(response).to have_http_status(:not_found)
        expect_no_model_asked
      end
    end

    it 'does not open a conversation through the address of another organisation' do
      in_org(other_organisation) do
        create(:membership, user: ben, organisation: other_organisation, active: true,
                            role: create(:role, organisation: other_organisation))
      end

      translate(path: translation_path(org: other_organisation))

      expect(response).to have_http_status(:not_found)
      expect_no_model_asked
      expect(kept).to be_nil
    end
  end

  # The page of the conversation: which message carries the link, and what the
  # link holds (conversations/_post.html.erb, ConversationsHelper#conversation_post_translation).
  describe 'the link at a message' do
    let(:german_text) { 'Ich schaue mir das morgen an und melde mich dann bei dir.' }

    def write(author, body)
      in_org do
        Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                        current_user: author, seen_up_to: nil).resource
      end
    end

    def show(reader)
      sign_in reader
      get organisation_conversation_path(organisation, conversation)
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    def link_at(page, post) = page.at_css("#conversation_post_#{post_id_of(post)} [data-conversation-translate-target='link']")
    def post_id_of(post) = post.respond_to?(:id) ? post.id : post

    it 'stands at a message of somebody else in another language than the reader reads' do
      link = link_at(show(ben), post_id)

      expect(link).to be_present
      # An icon button: its name says what it does, its content is the sign and no word.
      expect(link['aria-label']).to eq(sentence('components.translate.button'))
      expect(link.text.strip).to eq('')
      expect(link.at_css('i.bi-translate')).to be_present
      expect(link['data-url']).to eq(translation_path)
      expect(link['data-kept']).to be_nil
      expect(link['title']).to include(sentence('components.translate.recipient', provider: AiCredential.provider_display_names.fetch('openai')))
      expect(link['data-action']).to eq('click->conversation-translate#toggle')
    end

    # With a mouse the link shows at the message the pointer is on (hover-reveal:
    # its controller on the conversation, the message as the row, the link as what
    # appears). Switched, never faded: components/hover_reveal.css says why, and its
    # guard reads a marker written out in a template, which this one is not.
    it 'is what the hover-reveal of the conversation shows, at its message, without a transition' do
      page = show(ben)
      link = link_at(page, post_id)

      expect(link['data-hover-reveal-target']).to eq('actions')
      expect(link['aria-describedby']).to be_present
      expect(link['class']).not_to match(/transition/)
      row = link.ancestors('[data-hover-reveal-target="row"]').first
      expect(row['id']).to eq("conversation_post_#{post_id}")
      owner = row.ancestors('[data-controller~="hover-reveal"]').first
      expect(owner['data-controller'].split).to include('conversation-translate', 'hover-reveal')
    end

    it 'comes with a place for the translation in the language of the reader, empty and hidden' do
      holder = show(ben).at_css("#conversation_post_#{post_id} [data-conversation-translation='translation']")

      expect(holder['lang']).to eq('de')
      expect(holder['class'].split).to include('hidden')
      expect(holder.text).to eq('')
    end

    it 'does not stand at a message in the language of the reader' do
      german = write(ada, german_text)
      page = show(ben)

      expect(link_at(page, german)).to be_nil
      expect(link_at(page, post_id)).to be_present
    end

    it 'follows the reader: the same page gives a reader of English the link at the German message' do
      german = write(ada, german_text)
      page = show(erin)

      expect(link_at(page, german)).to be_present
      expect(link_at(page, post_id)).to be_nil
    end

    it 'never stands at the own message of the reader, whatever its language' do
      expect(link_at(show(ada), post_id)).to be_nil
    end

    it 'does not stand at a message too short to tell a language' do
      short = write(ada, 'Thanks!')

      expect(link_at(show(ben), short)).to be_nil
    end

    it 'does not stand at a system entry' do
      entry = in_org { create(:conversation_post, :system, conversation: Conversation.find(conversation.id), user: ada) }
      page = show(ben)

      expect(page.at_css("#conversation_post_#{entry.id}")).to be_present
      expect(link_at(page, entry)).to be_nil
    end

    it 'does not stand anywhere while the AI of the organisation cannot translate' do
      organisation.update!(ai_enabled: false)
      page = show(ben)

      expect(page.at_css("#conversation_post_#{post_id}")).to be_present
      expect(page.css("[data-conversation-translate-target='link']")).to be_empty
    end

    it 'asks no provider to draw the page' do
      show(ben)

      expect_no_model_asked
    end

    describe 'with a kept translation' do
      let(:markup) { %(<img src=x onerror="alert(1)">\n\n"Zitat" & <b>fett</b>) }

      before { in_org { ConversationPost.find(post_id).keep_translation!(language: 'de', text: markup) } }

      it 'holds the translation as text, so the click asks nobody' do
        link = link_at(show(ben), post_id)

        expect(link['data-kept']).to eq(markup)
      end

      it 'carries it in an attribute only: none of it is markup of the page' do
        page = show(ben)

        expect(page.at_css("#conversation_post_#{post_id} img")).to be_nil
        expect(page.at_css("#conversation_post_#{post_id} b")).to be_nil
        expect(response.body).not_to include('<img src=x')
      end

      it 'stands also while the AI of the organisation cannot translate' do
        organisation.update!(ai_enabled: false)

        expect(link_at(show(ben), post_id)['data-kept']).to eq(markup)
      end

      it 'is the reader\'s language only: a reader of English gets no German translation' do
        german = write(ada, german_text)
        in_org { ConversationPost.find(german.id).keep_translation!(language: 'de', text: 'nur für deutsche Leser') }

        link = link_at(show(erin), german)

        expect(link['data-kept']).to be_nil
        expect(response.body).not_to include('nur für deutsche Leser')
      end

      it 'does not come to the author of the message' do
        show(ada)

        expect(response.body).not_to include('onerror')
      end
    end

    it 'comes with a page of posts that is loaded later' do
      sign_in ben
      get timeline_organisation_conversation_path(organisation, conversation, after: 0),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(translation_path)
      expect(response.body).to include('data-conversation-translate-target="link"')
    end

    it 'gives the conversation the controller and its sentences once' do
      holder = show(ben).at_css('[data-controller~="conversation-translate"]')

      expect(holder['data-conversation-translate-translate-value']).to eq(sentence('components.translate.button'))
      expect(holder['data-conversation-translate-original-value']).to eq(sentence('components.translate.show_original'))
      expect(holder['data-conversation-translate-busy-value']).to eq(sentence('components.translate.busy'))
      expect(holder['data-conversation-translate-failed-value']).to eq(sentence('services.translations.failed'))
      expect(holder['data-conversation-translate-throttled-value']).to eq(sentence('services.translations.throttled'))
    end

    it 'has the new word in both languages' do
      expect(sentence('components.translate.show_original', locale: :de)).to eq('Original zeigen')
      expect(sentence('components.translate.show_original', locale: :en)).to eq('Show original')
    end
  end

  describe 'the switch of the conversations' do
    it 'shuts the door with the others, for a reader as well' do
      switch_conversations(on: false)
      sign_in ben

      translate

      expect_not_found
    end

    # The route sees the person of the session alone; one it cannot see passes it,
    # and the controller closes the door itself (ConversationsSwitch).
    it 'shuts the door in the controller as well, for a person the route could not see' do
      switch_conversations(on: false)
      allow(ConversationsSwitch).to receive(:person_of).and_return(nil)
      sign_in ben

      translate

      expect_not_found
    end

    it 'opens it where the organisation has its own switch on' do
      switch_conversations(on: false)
      organisation.update!(conversations_enabled: true)
      sign_in ben

      translate

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => german, 'language' => 'de')
    end
  end

  describe 'where a translation cannot be made' do
    before { sign_in ben }

    it 'answers 403 with the sentence every AI surface says, asks no model and keeps nothing' do
      organisation.update!(ai_enabled: false)

      translate

      expect(response).to have_http_status(:forbidden)
      expect(answer).to eq('error' => sentence('shared.ai.disabled_member_hint'), 'code' => 'unavailable')
      expect_no_model_asked
      expect(kept).to be_nil
    end

    it 'answers 429 with the quota sentence once the month is spent' do
      allow(provider).to receive(:chat).and_raise(Lalabase::Llm::QuotaExceededError)

      translate

      expect(response).to have_http_status(:too_many_requests)
      expect(answer).to eq('error' => sentence('shared.ai.quota_exhausted_member_hint'), 'code' => 'quota_exceeded')
      expect(kept).to be_nil
    end

    it 'answers 503 when the model fails, repeats nothing of its error and keeps nothing' do
      allow(provider).to receive(:chat).and_raise(Lalabase::Llm::Provider::Error, "echo: #{message}")

      translate

      expect(response).to have_http_status(:service_unavailable)
      expect(answer).to eq('error' => sentence('services.translations.failed'), 'code' => 'failed')
      expect(response.body).not_to include('Okapi')
      expect(kept).to be_nil
    end

    it 'keeps no half translation' do
      allow(provider).to receive(:chat).and_return(
        { content: 'Hallo zusammen, die Okapi-Lief', stop_reason: 'length', model_used: 'small-model', token_usage: {} }
      )

      translate

      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).not_to include('Okapi')
      expect(kept).to be_nil
    end

    it 'keeps no partial content from a provider-side filter' do
      allow(provider).to receive(:chat).and_return(content: 'Teiltext', stop_reason: 'content_filter', token_usage: {})
      translate
      expect(response).to have_http_status(:service_unavailable)
      expect(kept).to be_nil
    end

    it 'refuses a message over the cap of a translation and names the cap' do
      long = in_org do
        Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), current_user: ada,
                                        params: { body: 'word ' * ((Translations::Draft::MAX_CHARS / 5) + 1) },
                                        seen_up_to: nil).resource
      end

      translate(path: translation_path(post: long.id))

      expect(response).to have_http_status(:unprocessable_content)
      expect(answer).to eq('error' => sentence('services.translations.too_long', max: '6.000'), 'code' => 'too_long')
      expect(chat_calls).to be_empty
    end
  end

  # Every first request for a language spends the organisation's AI: a page of
  # another site must not be able to ask in a reader's name. The test
  # environment switches the check off, so it is switched on here.
  describe 'the page token' do
    around do |example|
      was = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = was
    end

    before { sign_in ben }

    it 'refuses a request without it, asks no model and keeps nothing' do
      translate

      expect(response).not_to be_successful
      expect(chat_calls).to be_empty
      expect(kept).to be_nil
    end

    it 'takes a request with the token of a page of this session' do
      get select_organisation_path
      token = response.body[/<meta name="csrf-token" content="([^"]+)"/, 1]
      expect(token).to be_present

      post translation_path, params: { recipient: recipient_key }, headers: { 'Accept' => 'application/json', 'X-CSRF-Token' => token }

      expect(response).to have_http_status(:ok)
      expect(answer).to eq('text' => german, 'language' => 'de')
    end
  end

  # One budget with the translate button of a field (rack_attack
  # translations/user): the real middleware with a counting store (the test
  # default never counts).
  describe 'the brake' do
    include ActiveSupport::Testing::TimeHelpers

    let(:limit) { Rack::Attack::TRANSLATIONS_LIMIT }

    around do |example|
      enabled_was = Rack::Attack.enabled
      store_was = Rack::Attack.cache.store
      Rack::Attack.enabled = true
      Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
      travel_to(Time.current) { example.run }
    ensure
      Rack::Attack.cache.store = store_was
      Rack::Attack.enabled = enabled_was
    end

    # The 429 of the brake, not the door's own for a spent quota (that one is JSON).
    def throttled?
      response.status == 429 && response.media_type != 'application/json'
    end

    it 'stops a person after the limit in a minute, and counts a draft in the same budget' do
      sign_in ben
      (limit - 1).times { translate }
      post organisation_translations_path(organisation), params: { text: 'Hallo', target: 'en' }, as: :json,
                                                         headers: { 'Accept' => 'application/json' }
      expect(response).to have_http_status(:ok)

      translate
      expect(throttled?).to be(true)

      sign_in cleo
      translate
      expect(response).to have_http_status(:ok)
    end

    it 'counts the address with a format behind it in the same bucket' do
      sign_in ben
      limit.times { translate(path: translation_path(format: :json)) }

      translate
      expect(throttled?).to be(true)
    end
  end
end
