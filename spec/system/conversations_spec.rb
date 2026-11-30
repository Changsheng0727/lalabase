# frozen_string_literal: true

require 'rails_helper'

# With two browsers and real clicks: one person starts a conversation, the
# other finds it in their inbox, opens it and answers; both write from pages
# that did not show the other's newest message; and then one of them loses the
# access while their page is still open.
#
# What the browser adds to the request specs:
# * the read is booked by the page and only once the newest message stood on
#   screen (the conversation-read controller), not by opening the page;
# * Enter sends a reply, and the answer brings along what the other wrote;
# * a page that is open when the participation ends can send nothing more.
RSpec.describe 'A conversation between two people', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
    # The newest message counts as shown after a moment on screen; a short one here.
    stub_const('ConversationsHelper::READ_AFTER_MS', 400)
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def conversation = Conversation.order(:created_at).last
  def posts = ConversationPost.where(conversation_id: conversation.id).in_order.to_a
  def row_of(user) = Notification.find_by!(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id)
  def read_mark(user) = conversation.read_position_of(user)

  def shown_texts
    all('#conversation_posts [data-conversation-post-body]').map { |body| body.text.strip }
  end

  def reply_with(text)
    field = find_by_id('conversation_reply')
    field.set(text)
    field.send_keys(:enter)
  end

  # The page has told the server that it showed this post.
  def expect_said_shown(post)
    expect(page).to have_css("[data-controller='conversation-read'][data-conversation-read-read-value='#{post.id}']", wait: 10)
  end

  it 'is started, received, opened, answered, written in at once, and closed for somebody who leaves' do
    # Both sign in on quiet pages first: the test sign-in belongs to the next request.
    sign_in ada
    visit organisation_conversations_path(organisation)
    expect(page).to have_text(I18n.t('views.organisations.conversations.index.empty_title'))
    Capybara.using_session(:ben) do
      page.driver.browser.manage.window.resize_to(1400, 900)
      sign_in ben
      visit organisation_notifications_path(organisation, state_filters: %w[read unread])
      expect(page).to have_css('#flash, body')
    end

    # Ada starts a conversation with Ben.
    find("a[title='#{I18n.t('views.organisations.conversations.shared.new_message')}']", match: :first).click
    check 'Ben Leser'
    fill_in I18n.t('views.organisations.conversations.new.body'), with: 'Guten Morgen Ben'
    fill_in I18n.t('views.organisations.conversations.new.conversation_title'), with: 'Budget Nord'
    click_button I18n.t('views.organisations.conversations.new.submit')

    expect(page).to have_css('[data-conversation-name]', text: 'Budget Nord')
    expect(shown_texts).to eq(['Guten Morgen Ben'])
    expect(row_of(ben)).to have_attributes(state: 'queued', group_count: 1)

    Capybara.using_session(:ben) do
      # Ben finds the row in his inbox; it names the event, not the title.
      visit organisation_notifications_path(organisation, state_filters: %w[read unread])
      row = find("[data-notification-id='#{row_of(ben).id}']")
      expect(row).to have_text(I18n.t('views.organisations.notifications.event_short.conversation_posted'))
      expect(row).to have_no_text('Budget Nord')

      # The row leads to the conversation. Arriving there has read nothing yet;
      # the page says what it showed once the message stood on screen.
      row.find('a', match: :first).click
      expect(page).to have_current_path(organisation_conversation_path(organisation, conversation), ignore_query: true)
      expect(shown_texts).to eq(['Guten Morgen Ben'])
      expect(page).to have_css('[data-conversation-new-divider]')
      expect_said_shown(posts.first)
      expect(row_of(ben).state).to eq('read')
      expect(read_mark(ben)).to eq(1)

      # Enter sends the reply; the field is empty again.
      reply_with('Hallo Ada')
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
      expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada'])
      expect(find_by_id('conversation_reply').value).to eq('')
    end

    # Ada's page showed one message. She asks for what came since.
    expect(shown_texts).to eq(['Guten Morgen Ben'])
    click_link I18n.t('views.organisations.conversations.show.newer')
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
    expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada'])

    # Both write at once: Ada first, then Ben from a page that has not shown
    # her message. His answer brings hers along, in the order of the conversation.
    reply_with('Ada schreibt')
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 3)
    Capybara.using_session(:ben) do
      expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada'])
      reply_with('Ben schreibt')
      expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 4)
      expect(shown_texts).to eq(['Guten Morgen Ben', 'Hallo Ada', 'Ada schreibt', 'Ben schreibt'])
    end
    expect(posts.map(&:position)).to eq([1, 2, 3, 4])

    # Ben's participation ends while his page is open. The page can send
    # nothing more, and the list shows him nothing.
    ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all
    Capybara.using_session(:ben) do
      reply_with('Noch schnell')
      expect(page).to have_no_css('#conversation_reply', wait: 10)
      expect(posts.map(&:plain_text_version)).to eq(['Guten Morgen Ben', 'Hallo Ada', 'Ada schreibt', 'Ben schreibt'])

      visit organisation_conversations_path(organisation)
      expect(page).to have_text(I18n.t('views.organisations.conversations.index.empty_title'))
      expect(page).to have_no_text('Budget Nord')
    end

    # Ada is alone in the conversation now, and a conversation nobody else reads
    # takes no message: the reply is refused, the reason stands beside the field
    # and the text is still in it.
    reply_with('Ada schreibt weiter')
    expect(page).to have_css('#conversation-composer-error', text: I18n.t('services.actors.conversations.alone'))
    expect(find_by_id('conversation_reply').value).to eq('Ada schreibt weiter')
    expect(posts.size).to eq(4)
  end

  # The list is reached and a conversation opened with the keyboard alone.
  it 'opens a conversation from the list with the keyboard' do
    result = Actors::StartConversation.call(organisation: organisation, current_user: ben,
                                            params: { title: 'Rückfrage', body: 'Kurze Frage', recipient_ids: [ada.id] })
    expect(result).to be_success
    sign_in ada
    visit organisation_conversations_path(organisation)

    link = find("[data-conversation-row='#{result.resource.id}'] a")
    expect(link['aria-label']).to include('Rückfrage').and include(I18n.t('views.organisations.conversations.index.unread_label', count: 1))
    link.send_keys(:enter)

    expect(page).to have_css('[data-conversation-name]', text: 'Rückfrage')
    expect(page).to have_field(I18n.t('views.organisations.conversations.composer.label'))
  end
end
