# frozen_string_literal: true

# What: Unit spec for Lalabase::Llm::ModelCatalogue, the models an organisation can
#   choose for its own access.
# Why: The settings page is drawn from this answer. It has to say something for every
#   state of an access (none, listed, a provider that does not answer, an endpoint
#   without a list), never raise, and never ask a provider at every visit.

require 'rails_helper'

RSpec.describe Lalabase::Llm::ModelCatalogue do
  let(:organisation) do
    create(:organisation, :ai_disabled, ai_provider: 'anthropic', ai_access_token: "sk-ant-#{'a' * 95}")
  end
  let(:provider_class) { Lalabase::Llm::AnthropicProvider }
  let(:probe) { instance_double(provider_class, class: provider_class) }

  def models(*pairs)
    pairs.map { |id, label| Lalabase::Llm::Provider::ChatModel.new(id: id, label: label || id) }
  end

  def stub_probe(listing)
    allow(probe).to receive(:chat_models) { listing.is_a?(Exception) ? raise(listing) : listing }
    allow(Lalabase::Llm::Factory).to receive(:own_chat_probe).with(organisation).and_return(probe)
  end

  def catalogue
    described_class.call(organisation: organisation)
  end

  describe 'without an own access' do
    it 'answers :none and asks nobody' do
      allow(Lalabase::Llm::Factory).to receive(:own_chat_probe).with(organisation).and_return(nil)

      expect(catalogue).to have_attributes(state: :none, none?: true, models: [], default: nil, chosen: nil)
    end
  end

  describe 'a provider that lists its models' do
    before do
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5'], ['claude-haiku-4-5-20251001', 'Claude Haiku 4.5']))
    end

    it "answers :listed with the models in the provider's order" do
      expect(catalogue).to have_attributes(state: :listed, listed?: true)
      expect(catalogue.models.map(&:id)).to eq(%w[claude-opus-5-5 claude-haiku-4-5-20251001])
    end

    it 'names the default by the name the list gives it' do
      expect(catalogue.default.to_h).to eq(id: 'claude-haiku-4-5-20251001', label: 'Claude Haiku 4.5')
    end

    it 'has no choice while none is stored' do
      expect(catalogue).to have_attributes(chosen: nil, chosen_outside_list: nil)
    end

    it 'names the stored choice' do
      organisation.update!(preferred_chat_model: 'claude-opus-5-5')

      expect(catalogue).to have_attributes(chosen: 'claude-opus-5-5', chosen_outside_list: nil)
    end

    it 'keeps a stored choice the list no longer names' do
      organisation.update!(preferred_chat_model: 'claude-3-opus-20240229')

      expect(catalogue).to have_attributes(chosen: 'claude-3-opus-20240229',
                                           chosen_outside_list: 'claude-3-opus-20240229')
    end

    it 'names a default the list does not hold by its id' do
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5']))

      expect(catalogue.default.to_h).to eq(id: 'claude-haiku-4-5-20251001', label: 'claude-haiku-4-5-20251001')
    end

    it 'lists a model once and drops one without an id' do
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5'], ['claude-opus-5-5', 'Again'], ['', 'Nameless']))

      expect(catalogue.models.map(&:label)).to eq(['Claude Opus 5.5'])
    end
  end

  describe 'a provider with a list that does not answer' do
    it 'answers :unavailable for an error, with the default and the stored choice' do
      organisation.update!(preferred_chat_model: 'claude-opus-5-5')
      stub_probe(Lalabase::Llm::Provider::AuthError.new('401'))

      expect(catalogue).to have_attributes(state: :unavailable, unavailable?: true, models: [],
                                           chosen: 'claude-opus-5-5', chosen_outside_list: 'claude-opus-5-5')
      expect(catalogue.default.id).to eq('claude-haiku-4-5-20251001')
    end

    it 'answers :unavailable for an error no provider maps' do
      stub_probe(SocketError.new('getaddrinfo'))

      expect(catalogue.state).to eq(:unavailable)
    end

    it 'answers :unavailable for an empty list' do
      stub_probe([])

      expect(catalogue.state).to eq(:unavailable)
    end

    it 'logs the class of the error and none of its words' do
      stub_probe(Lalabase::Llm::Provider::Error.new('words of the endpoint'))
      allow(Rails.logger).to receive(:warn)

      catalogue

      expect(Rails.logger).to have_received(:warn)
        .with("[ModelCatalogue] organisation #{organisation.id}: Lalabase::Llm::Provider::Error")
    end
  end

  describe "an endpoint of the customer's own" do
    let(:organisation) do
      create(:organisation, :ai_disabled, ai_provider: 'openai_compatible', ai_access_token: 'own-endpoint-key-123456',
                                          ai_api_base: 'https://llm.example.com/v1', preferred_chat_model: 'my-model')
    end
    let(:provider_class) { Lalabase::Llm::OpenAiCompatibleProvider }

    it 'answers :listed with what the endpoint lists, and has no default' do
      stub_probe(models(['my-model'], ['other-model']))

      expect(catalogue).to have_attributes(state: :listed, default: nil, chosen: 'my-model',
                                           chosen_outside_list: nil)
    end

    it 'answers :free_text when the endpoint lists nothing' do
      stub_probe([])

      expect(catalogue).to have_attributes(state: :free_text, free_text?: true, models: [], default: nil,
                                           chosen: 'my-model')
    end

    it 'answers :free_text when the endpoint has no list' do
      stub_probe(Faraday::ResourceNotFound.new('404'))

      expect(catalogue.state).to eq(:free_text)
    end

    it 'answers :free_text for a provider that offers no list at all' do
      stub_probe(nil)

      expect(catalogue.state).to eq(:free_text)
    end
  end

  describe 'the kept list' do
    include ActiveSupport::Testing::TimeHelpers

    let(:store) { ActiveSupport::Cache::MemoryStore.new }

    before { allow(Rails).to receive(:cache).and_return(store) }

    it 'asks the provider once for two visits' do
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5']))

      first = catalogue
      second = catalogue

      expect(probe).to have_received(:chat_models).once
      expect(second.models.map(&:to_h)).to eq(first.models.map(&:to_h))
    end

    it 'asks again after an hour' do
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5']))

      catalogue
      travel_to(61.minutes.from_now) { catalogue }

      expect(probe).to have_received(:chat_models).twice
    end

    it 'keeps a failure for a minute only' do
      stub_probe(Lalabase::Llm::Provider::RateLimitError.new('429'))

      catalogue
      expect(catalogue.state).to eq(:unavailable)
      expect(probe).to have_received(:chat_models).once

      travel_to(2.minutes.from_now) { catalogue }
      expect(probe).to have_received(:chat_models).twice
    end

    it 'asks again for another key' do
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5']))

      catalogue
      organisation.update!(ai_access_token: "sk-ant-#{'b' * 95}")
      catalogue

      expect(probe).to have_received(:chat_models).twice
    end

    it 'keeps plain values under a key that holds neither the token nor a plain digest of it' do
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5']))
      allow(store).to receive(:write).and_call_original

      catalogue

      expect(store).to have_received(:write) do |key, value, _options|
        expect(key).to start_with("ai_model_catalogue/v1/#{organisation.id}/anthropic/")
        expect(key).not_to include(organisation.ai_access_token)
        expect(key).not_to include(Digest::SHA256.hexdigest(organisation.ai_access_token).first(16))
        expect(value).to eq([['claude-opus-5-5', 'Claude Opus 5.5']])
      end
    end

    it 'does not hand one organisation the list of another' do
      other = create(:organisation, :ai_disabled, ai_provider: 'anthropic',
                                                  ai_access_token: organisation.ai_access_token)
      other_probe = instance_double(provider_class, class: provider_class, chat_models: models(['claude-other']))
      stub_probe(models(['claude-opus-5-5', 'Claude Opus 5.5']))
      allow(Lalabase::Llm::Factory).to receive(:own_chat_probe).with(other).and_return(other_probe)

      catalogue

      expect(described_class.call(organisation: other).models.map(&:id)).to eq(%w[claude-other])
    end
  end
end
