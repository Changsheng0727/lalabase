# frozen_string_literal: true

require 'rails_helper'

# A starter question of the overview in a real browser (plan of the overview 5.8, D2): a click
# opens the assistant's lane and asks the question as the first message of a NEW thread, once;
# a draft standing in the lane's field is kept, and nothing is sent. Which question does what
# without a browser: spec/javascript/lib/assistant_starter.test.js; where they stand:
# spec/requests/organisations/overview_starter_questions_spec.rb.
RSpec.describe 'Starter questions on the overview', type: :system do
  before { driven_by :selenium_chrome_headless_full }
  before { Prosopite.pause }
  after { Prosopite.resume }

  let(:organisation) do
    create(:organisation, assistant_enabled: true, ai_enabled: true,
                          ai_provider: 'openai', ai_access_token: 'sk-org-own-1234567890abcdef')
  end
  let(:user) { create(:user) }
  let(:question) { I18n.t('overview.starter_questions.start_today') }

  before do
    ActsAsTenant.current_tenant = organisation
    role = create(:admin_role, organisation: organisation)
    create(:permission, role: role, category: 'assistant', action: 'use_assistant', allowed: true)
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    sign_in user
  end

  after { ActsAsTenant.current_tenant = nil }

  def threads = ActsAsTenant.with_tenant(organisation) { Chat.where(user: user).order(:created_at).to_a }
  def first_question(chat) = ActsAsTenant.with_tenant(organisation) { chat.chatposts.order(:created_at).first.content.to_s }

  def ask(from: '#overview')
    within("#{from} nav[data-starter-questions]") { click_button question }
  end

  it 'opens the lane and asks the question as the first message of a new thread, once' do
    visit organisation_root_path(organisation)
    expect(page).to have_no_css('#assistant_panel textarea', visible: true)

    ask

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(threads.size).to eq(1)
    expect(first_question(threads.first)).to include(question)
    expect(ActsAsTenant.with_tenant(organisation) { Chatpost.where(chat: threads.first).count }).to eq(1)
  end

  it 'starts a thread of its own beside the one the lane shows' do
    earlier = ActsAsTenant.with_tenant(organisation) do
      create(:chat, :org_thread, organisation: organisation, user: user).tap do |chat|
        chat.chatposts.first.update!(user: user, content: 'Eine fruehere Frage')
      end
    end
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click
    expect(page).to have_css('#assistant_panel [data-chat-role]', text: 'Eine fruehere Frage')

    ask

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(page).to have_no_css('#assistant_panel [data-chat-role]', text: 'Eine fruehere Frage')
    expect(threads.size).to eq(2)
    expect(first_question(threads.last)).to include(question)
    expect(ActsAsTenant.with_tenant(organisation) { earlier.chatposts.count }).to eq(1)
  end

  it 'keeps a draft standing in the field and sends nothing' do
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click
    field = find('#assistant_panel textarea')
    field.fill_in(with: 'Halb geschrieben')

    ask

    expect(find('#assistant_panel textarea').value).to eq('Halb geschrieben')
    expect(page).to have_no_css('#assistant_panel [data-chat-role]')
    expect(threads).to be_empty

    ask(from: '#assistant_panel')

    expect(find('#assistant_panel textarea').value).to eq('Halb geschrieben')
    expect(threads).to be_empty
  end

  it 'asks from the empty lane as well' do
    visit organisation_root_path(organisation)
    find('#assistant-panel-trigger').click

    ask(from: '#assistant_panel')

    expect(page).to have_css('#assistant_panel [data-chat-role]', text: question)
    expect(threads.size).to eq(1)
    expect(first_question(threads.first)).to include(question)
  end
end
