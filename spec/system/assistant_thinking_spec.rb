# frozen_string_literal: true

require 'rails_helper'

# The line under the transcript while the assistant is at work: three pulsing dots
# and "Denkt nach …" until text arrives, the dots alone while it streams, nothing
# once the answer is complete (components/assistant_thinking.css).
#
# Whether it shows is a selector on the LAST bubble's data-assistant-busy, and
# which bubble is the last one changes with every broadcast, so only a browser
# that loads the stylesheet can settle it: the faithful driver, not the default
# one, which switches stylesheets off. The posts are written here the way
# ChatResponseJob writes them, and reach the page by the model's own broadcasts.
RSpec.describe 'The assistant at work', type: :system do
  let(:organisation) do
    create(:organisation, assistant_enabled: true, ai_enabled: true,
                          ai_provider: 'openai', ai_access_token: 'sk-org-own-1234567890abcdef')
  end
  let(:user) { create(:user) }

  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      role = create(:admin_role, organisation: organisation)
      create(:permission, role: role, category: 'assistant', action: 'use_assistant', allowed: true)
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
  end

  let!(:chat) do
    ActsAsTenant.with_tenant(organisation) do
      chat = create(:chat, :org_thread, organisation: organisation, user: user)
      chat.chatposts.first.update!(user: user, content: 'Was steht diese Woche an?')
      chat
    end
  end

  before do
    driven_by :selenium_chrome_headless_full
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    sign_in user
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  let(:line)  { '#assistant_panel [data-testid="assistant-thinking"]' }
  let(:label) { "#{line} .assistant-thinking__label" }
  let(:dots)  { "#{line} .assistant-thinking__dots" }

  def open_thread
    visit organisation_root_path(organisation_id: organisation.id, assistant_chat_id: chat.id)
    expect(page).to have_css("#assistant-panel-chat[data-chat-id='#{chat.id}']")
    # Both streams of the panel (the shared one and the owner's own) listen before
    # anything is written: a broadcast is not replayed.
    expect(page).to have_css('#assistant-panel-chat turbo-cable-stream-source[connected]', visible: :all, count: 2)
  end

  def write(&)
    ActsAsTenant.with_tenant(organisation, &)
  end

  # Where something is drawn, not where it stands in the markup.
  def top_of(selector) = page.evaluate_script("document.querySelector(#{selector.to_json}).getBoundingClientRect().top")
  def bottom_of(selector) = page.evaluate_script("document.querySelector(#{selector.to_json}).getBoundingClientRect().bottom")

  def bubble(post) = "#assistant_panel ##{ActionView::RecordIdentifier.dom_id(post)}"

  it 'stands under the question until the answer is complete, and says less once the answer is being written' do
    open_thread
    question = chat.chatposts.first

    # 1. The question is the last post: no answer bubble exists yet (queue, retrieval).
    expect(page).to have_css(label, text: I18n.t('views.organisations.chats.chat_show.thinking'))
    expect(page).to have_css(dots)
    expect(top_of(line)).to be >= bottom_of(bubble(question))

    # 2. ChatResponseJob's empty bubble arrives. The broadcast appends it BEHIND the
    #    line in the markup; the line is still drawn under it.
    answer = write do
      chat.chatposts.create!(organisation: organisation, role: :assistant, content: '')
    end
    expect(page).to have_css("#{bubble(answer)}[data-assistant-busy='thinking']", visible: :all)
    stands_behind_the_line = page.evaluate_script(<<~JS)
      (() => {
        const line = document.querySelector(#{line.to_json})
        const post = document.querySelector(#{bubble(answer).to_json})
        return !!(line.compareDocumentPosition(post) & Node.DOCUMENT_POSITION_FOLLOWING)
      })()
    JS
    expect(stands_behind_the_line).to be(true)
    expect(page).to have_css(label)
    expect(top_of(line)).to be >= bottom_of(bubble(answer))

    # 3. The text streams in: the dots stay, the words go.
    write { answer.update!(content: 'Diese Woche stehen drei Tickets an') }
    expect(page).to have_css(bubble(answer), text: 'Diese Woche stehen drei Tickets an')
    expect(page).to have_no_css(label)
    expect(page).to have_css(dots)
    expect(top_of(line)).to be >= bottom_of(bubble(answer))

    # 4. The folded final write completes the answer: the line goes.
    write { answer.update!(content: 'Diese Woche stehen drei Tickets an.', model_used: 'gpt-x') }
    expect(page).to have_no_css(line)
    expect(page).to have_css(line, visible: :hidden)
  end

  it 'shows nothing under a thread whose last answer is complete' do
    write do
      chat.chatposts.create!(organisation: organisation, role: :assistant, content: 'Drei Tickets.', model_used: 'gpt-x')
    end

    open_thread

    expect(page).to have_css('#assistant_panel [data-chat-role="assistant"]', text: 'Drei Tickets.')
    expect(page).to have_no_css(line)
  end

  it 'shows nothing under an answer that ended in error copy' do
    write do
      chat.chatposts.create!(organisation: organisation, role: :assistant, content: 'Der Dienst ist nicht erreichbar.',
                             analysis_context: { 'provenance' => [] })
    end

    open_thread

    expect(page).to have_css('#assistant_panel [data-chat-role="assistant"]', text: 'Der Dienst ist nicht erreichbar.')
    expect(page).to have_no_css(line)
  end
end
