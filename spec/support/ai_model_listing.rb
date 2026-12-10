# frozen_string_literal: true

# No example asks a provider for its models.
#
# "Eigene Konfiguration" lists the models of the stored key while the page is drawn
# (Lalabase::Llm::ModelCatalogue through Factory.own_chat_probe). In a request or a
# browser spec that would be a real request to the provider for every page with a
# stored key. So the list of an own access is an answer of the example: none until it
# names one (the page then shows the list as unavailable), or what `stub_ai_model_list`
# was handed. Google keeps its own answer: its list is a constant and asks nobody.
module AiModelListing
  class NoListInSpecs < StandardError; end

  # stub_ai_model_list(['claude-opus-5-5', 'Claude Opus 5.5'], ['claude-haiku-4-5'])
  # or stub_ai_model_list(SomeError.new) for a provider that does not answer.
  def stub_ai_model_list(*models)
    @ai_model_list = models
  end

  def keep_ai_model_lists_offline
    allow(Lalabase::Llm::Factory).to receive(:own_chat_probe).and_wrap_original do |original, organisation|
      original.call(organisation)&.tap do |provider|
        next if provider.is_a?(Lalabase::Llm::GoogleVertexProvider)

        allow(provider).to receive(:chat_models) { ai_model_list_answer }
      end
    end
  end

  private

  def ai_model_list_answer
    raise NoListInSpecs if @ai_model_list.nil?
    raise @ai_model_list.first if @ai_model_list.first.is_a?(Exception)

    @ai_model_list.map do |id, label|
      Lalabase::Llm::Provider::ChatModel.new(id: id, label: label || id)
    end
  end
end

RSpec.configure do |config|
  %i[request system].each do |type|
    config.include AiModelListing, type: type
    config.before(:each, type: type) { keep_ai_model_lists_offline }
  end
end
