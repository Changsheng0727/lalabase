# frozen_string_literal: true

require 'rails_helper'

# What:  "Eigene Konfiguration" in a browser: which fields of the access a provider
#        shows, and the model choice of a stored access.
# Why:   the request specs read the markup, and the markup was right while the page
#        was not. A field of another provider carried the `hidden` attribute and a
#        layout class on one element, the class won, and the field stood on the page
#        switched off: four of six fields that could not be filled. Only a browser
#        sees what a stylesheet makes of an attribute.
# How:   an account admin; the list of the models is the example's (the suite asks
#        no provider, spec/support/ai_model_listing.rb).
RSpec.describe 'Own AI configuration', type: :system do
  let(:organisation) { create(:organisation, :ai_disabled, name: 'Nord GmbH', ai_provider: 'anthropic') }
  let(:admin) { create(:user) }
  let(:anthropic_key) { "sk-ant-#{'a' * 95}" }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: admin, organisation: organisation, active: true,
                          role: create(:admin_role, organisation: organisation))
    end
    sign_in admin
  end

  let(:fields) do
    %w[ai_access_token ai_access_token_json ai_organization_id_field ai_api_base_field preferred_chat_model_field]
  end

  def drawn_fields
    fields.select { |id| page.has_css?("##{id}", visible: :visible, wait: 0) }
  end

  describe 'the fields of the access' do
    it 'shows only the fields of the chosen provider, and each of them takes input' do
      visit organisation_ai_configuration_path(organisation)
      wait_for_stimulus('#ai_configuration_form', 'ai-configuration-fields')

      expect(drawn_fields).to eq(%w[ai_access_token])

      select AiCredential.provider_display_names.fetch('openai'), from: 'ai_provider'
      expect(drawn_fields).to eq(%w[ai_access_token ai_organization_id_field])

      select AiCredential.provider_display_names.fetch('google'), from: 'ai_provider'
      expect(drawn_fields).to eq(%w[ai_access_token_json])

      select AiCredential.provider_display_names.fetch('openai_compatible'), from: 'ai_provider'
      expect(drawn_fields).to eq(%w[ai_access_token ai_api_base_field preferred_chat_model_field])
      expect(drawn_fields.map { |id| find("##{id}").disabled? }).to all(be(false))
    end
  end

  describe 'the model of a stored access' do
    before do
      organisation.update!(ai_access_token: anthropic_key)
      stub_ai_model_list(['claude-opus-5-5', 'Claude Opus 5.5'], ['claude-haiku-4-5-20251001', 'Claude Haiku 4.5'])
    end

    it 'is chosen from a list and saved without the key being asked for' do
      visit organisation_ai_configuration_path(organisation)

      expect(page).to have_select('ai_model_choice', selected: I18n.t(
        'views.organisations.ai_overview.configuration.model_default_option', model: 'Claude Haiku 4.5'
      ))
      expect(page).to have_no_css('#ai_access_token', visible: :visible)

      select 'Claude Opus 5.5 (claude-opus-5-5)', from: 'ai_model_choice'
      within('#ai_model_form') { click_button I18n.t('views.organisations.ai_overview.configuration.save') }

      expect(page).to have_select('ai_model_choice', selected: 'Claude Opus 5.5 (claude-opus-5-5)')
      expect(organisation.reload).to have_attributes(preferred_chat_model: 'claude-opus-5-5',
                                                     ai_access_token: anthropic_key)
    end

    it 'keeps the fields of the access closed until they are asked for' do
      visit organisation_ai_configuration_path(organisation)

      expect(drawn_fields).to eq([])

      find('#ai_access_details summary').click

      expect(drawn_fields).to eq(%w[ai_access_token])
    end
  end
end
