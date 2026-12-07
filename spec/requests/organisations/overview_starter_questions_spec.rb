# frozen_string_literal: true

require 'rails_helper'

# The three questions to the assistant on the overview and in the empty lane
# (Overview::StarterQuestionsComponent, plan of the overview 5.8, D2). They exist only where
# the assistant can answer: for a person with the assistant pair (the organisation's flag and
# use_assistant) in an organisation where chat has an AI route. Elsewhere nothing is rendered,
# not a control that cannot work. A click is the browser's (spec/system/
# overview_starter_questions_spec.rb); here: where they stand, and what they would ask.
RSpec.describe 'Starter questions for the assistant', type: :request do
  let(:organisation) do
    create(:organisation, assistant_enabled: true, ai_enabled: true,
                          ai_provider: 'openai', ai_access_token: 'sk-org-own-1234567890abcdef')
  end

  before { ActsAsTenant.current_tenant = organisation }
  after  { ActsAsTenant.current_tenant = nil }

  def member(assistant:)
    user = create(:user)
    ActsAsTenant.with_tenant(organisation) do
      role = create(:role, organisation: organisation, title: "Role #{SecureRandom.hex(3)}")
      create(:permission, role: role, category: 'assistant', action: 'use_assistant', allowed: true) if assistant
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
    user
  end

  def questions_on(path, user)
    sign_in user
    get path
    expect(response).to have_http_status(:ok)
    nav = Nokogiri::HTML(response.body).at_css('nav[data-starter-questions]')
    nav&.css('button')&.map { |button| button['data-assistant-trigger-question-value'] }
  end

  let(:questions) do
    %w[since_yesterday start_today my_week].map { |key| I18n.t("overview.starter_questions.#{key}") }
  end

  def overview = organisation_root_path(organisation)
  def lane = organisation_assistant_panel_path(organisation_id: organisation.id)

  it 'stand on the overview, each button asking its own words' do
    sign_in member(assistant: true)
    get overview

    nav = Nokogiri::HTML(response.body).at_css('nav[data-starter-questions]')
    buttons = nav.css('button')
    expect(buttons.map { |button| button.text.strip }).to eq(questions)
    expect(buttons.map { |button| button['data-assistant-trigger-question-value'] }).to eq(questions)
    expect(buttons.map { |button| button['data-action'] }.uniq).to eq(['assistant-trigger#ask'])
    expect(buttons.map { |button| button['type'] }.uniq).to eq(['button'])
  end

  it 'stand in the empty lane, where a thread can start' do
    expect(questions_on(lane, member(assistant: true))).to eq(questions)
  end

  it 'are not offered beside a running conversation' do
    user = member(assistant: true)
    ActsAsTenant.with_tenant(organisation) do
      chat = create(:chat, :org_thread, organisation: organisation, user: user)
      chat.chatposts.first.update!(user: user, content: 'Eine laufende Frage')
    end

    expect(questions_on(lane, user)).to be_nil
  end

  it 'are absent for a person without use_assistant, and the overview still stands' do
    expect(questions_on(overview, member(assistant: false))).to be_nil
    expect(response.body).to include(I18n.t('overview.widgets.today'))
  end

  it 'are absent where the organisation has the assistant switched off' do
    organisation.update!(assistant_enabled: false)

    expect(questions_on(overview, member(assistant: true))).to be_nil
  end

  it 'are absent where chat has no AI route, on the overview and in the lane' do
    organisation.update!(ai_access_token: nil)
    user = member(assistant: true)

    expect(questions_on(overview, user)).to be_nil
    expect(questions_on(lane, user)).to be_nil
  end
end
