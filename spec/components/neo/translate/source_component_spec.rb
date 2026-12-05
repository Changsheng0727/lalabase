# frozen_string_literal: true

require 'rails_helper'

# Whose AI the translate button asks: the organisation's part, invisible.
# Pinned here: the door of THIS organisation, the answer of the registry row
# the door asks as well, the provider named only where a text would be sent,
# and the notice, whose link only somebody who may open the AI area gets.
RSpec.describe Neo::Translate::SourceComponent, type: :component do
  let(:organisation) { create(:organisation, ai_enabled: true) }
  let(:admin) { member_with(Role::ACCOUNT_ADMIN_TITLE) }
  let(:member) { member_with('Mitarbeit') }

  def member_with(title)
    user = create(:user)
    ActsAsTenant.with_tenant(organisation) do
      role = create(:role, organisation: organisation, title: title)
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
    user
  end

  def availability(reason)
    Lalabase::Llm::FeatureRegistry::Availability.new(available: reason.nil?, reason: reason, required_provider: 'openai')
  end

  # Exactly the row of this feature answers; a component keyed to another row
  # asks a double that does not know the question.
  def answer_gate(reason)
    allow(organisation).to receive(:ai_available_for?).with(:draft_translation).and_return(availability(reason))
  end

  def render_source(user: admin)
    render_inline(described_class.new(organisation: organisation, user: user))
  end

  let(:source) { page.find('[data-neo-translate-target="source"]', visible: :all) }
  # The notice is a template: its markup is not part of the page until a click puts it there.
  # Read from the markup as it was written: an HTML5 parser keeps what a template
  # holds outside the tree.
  let(:notice) { Capybara.string(rendered_content[%r{<template>(.*)</template>}m, 1]) }

  it 'is invisible' do
    answer_gate(nil)
    render_source

    expect(source[:hidden]).to be_present
  end

  # The button asks the source of the organisation the form writes in and no other.
  it 'names its organisation' do
    answer_gate(nil)
    render_source

    expect(source['data-organisation']).to eq(organisation.id)
  end

  context 'where the AI can translate' do
    before { answer_gate(nil) }

    it 'names the door of its organisation and says that it is open' do
      render_source

      expect(source['data-url']).to eq("/org/#{organisation.to_param}/translations")
      expect(source['data-available']).to eq('true')
    end

    it 'names the provider of the rung the feature routes on' do
      allow(Lalabase::Llm::Factory).to receive(:chat_recipient_label).with(organisation, utility: true).and_return('Beispiel-KI')

      render_source

      expect(source['data-recipient']).to eq(I18n.t('components.translate.recipient', provider: 'Beispiel-KI', raise: true))
    end

    it 'names the provider as the AI settings name it, without a stub' do
      render_source

      expect(source['data-recipient']).to include(AiCredential.provider_display_names.fetch('openai'))
    end

    it 'holds no notice' do
      render_source

      expect(page).to have_no_css('template', visible: :all)
    end
  end

  context 'where the AI is off' do
    before { answer_gate(:ai_disabled) }

    it 'says that the door is shut and names no provider: nothing would be sent' do
      render_source

      expect(source['data-available']).to eq('false')
      expect(source['data-recipient']).to be_nil
    end

    it 'says what the button is, that it needs the AI, and why the AI cannot translate' do
      render_source

      expect(notice).to have_text(I18n.t('shared.ai.features.draft_translation', raise: true))
      expect(notice).to have_text(I18n.t('components.translate.unavailable.intro', raise: true))
      expect(notice).to have_text(I18n.t('shared.ai.disabled_member_hint', raise: true))
    end

    it 'gives somebody who may open the AI area the way there, in a new tab so the draft stays' do
      render_source(user: admin)

      link = notice.find_link(I18n.t('components.translate.unavailable.link', raise: true))
      expect(link[:href]).to eq("/org/#{organisation.to_param}/ai")
      expect(link[:target]).to eq('_blank')
    end

    it 'gives a member no link: the area would answer "not allowed"' do
      render_source(user: member)

      expect(notice).to have_text(I18n.t('shared.ai.disabled_member_hint'))
      expect(notice).to have_no_css('a')
    end

    it 'asks the right of the organisation it is rendered for, whatever the tenant is' do
      other = create(:organisation)

      ActsAsTenant.with_tenant(other) { render_source(user: admin) }

      expect(notice).to have_link(I18n.t('components.translate.unavailable.link'))
    end
  end

  context 'where the AI is on and no access is set up' do
    before { answer_gate(:no_credential) }

    it 'says that reason, in the registry\'s own sentence' do
      render_source

      expect(source['data-available']).to eq('false')
      expect(notice).to have_text(
        Lalabase::Llm::FeatureRegistry.unavailable_hint(availability(:no_credential), organisation)
      )
    end
  end
end
