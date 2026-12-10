# frozen_string_literal: true

# The model choice of "Eigene Konfiguration": how the answer of
# Lalabase::Llm::ModelCatalogue reads on the page.
module AiConfigurationHelper
  # The options of the model select. First the provider's default (an empty value:
  # nothing is stored, and the default follows the application), then a stored choice
  # the list does not name, so saving the form never changes it unasked, then the list.
  def ai_model_options(catalogue)
    default = catalogue.default
    outside = catalogue.chosen_outside_list
    options = []
    options << [t('views.organisations.ai_overview.configuration.model_default_option', model: default.label), ''] if default
    options << [t('views.organisations.ai_overview.configuration.model_not_listed_option', model: outside), outside] if outside
    options + catalogue.models.map { |model| [ai_model_name(model), model.id] }
  end

  # A model as a person reads it, with the name a request sends where the two differ.
  def ai_model_name(model)
    model.label == model.id ? model.id : "#{model.label} (#{model.id})"
  end

  # The model line of the stored state, nil where there is neither a choice nor a
  # default to name (an endpoint of the customer's own without a model yet).
  def ai_current_model_line(catalogue)
    if catalogue.chosen.present?
      listed = catalogue.models.find { |model| model.id == catalogue.chosen }
      t('views.organisations.ai_overview.configuration.current_model', model: listed ? ai_model_name(listed) : catalogue.chosen)
    elsif catalogue.default
      t('views.organisations.ai_overview.configuration.current_model_default', model: catalogue.default.label)
    end
  end
end
