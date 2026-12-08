# frozen_string_literal: true

require 'rails_helper'

# What: the line under the reader's own newest message of a conversation, "Wer bis 11:34
#   nicht liest, wird nach seinen Einstellungen benachrichtigt." (_after_send.html.erb,
#   conversation_after_send_controller, lib/conversation_after_send.js).
# Why: the line promises something about the newest message only. It must come with a reply
#   sent from the page, go when somebody else writes (a live answer brings that message), move
#   to the next own message, go at its time, and stand on a phone as on a desk. Its time is the
#   reader's (the mail names the same posts in the recipient's zone), and a screen reader hears
#   it through the conversation's own live region: the line arrives inside a post, already full.
# How: a real browser with the live signal; the other person writes through the actor the page
#   uses. The time of a message is moved in the database where an example needs one from before.
#   The reader lives in New York, so the zone of the application (UTC) and the default zone of
#   an account (Berlin) would both show another time.
RSpec.describe 'The line after sending a message', :conversations_on, type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin', timezone: 'America/New_York') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:conversation) do
    Actors::StartConversation.call(organisation: organisation, current_user: ben,
                                   params: { title: 'Budget Nord', body: 'Guten Morgen', recipient_ids: [ada.id] }).resource
  end

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
    conversation
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def post_by(author, body)
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                             current_user: author)
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  def line_for(post)
    deadline = (post.created_at + Conversations::MailJob::AWAY_WAIT).in_time_zone(ada.time_zone)
    I18n.t('views.organisations.conversations.show.after_send', time: I18n.l(deadline, format: :clock))
  end

  def announced
    find('[data-conversation-after-send-target="announcer"]', visible: :all).text(:all)
  end

  # The words of every line on the page, in the order of the posts (an empty line is '').
  def lines
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll('#conversation_posts [data-conversation-after-send]'))
           .map((line) => line.textContent)
    JS
  end

  def open_conversation(**options)
    sign_in ada
    visit organisation_conversation_path(organisation, conversation, **options)
    expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
  end

  def reply_with(text)
    field = find_by_id('conversation_reply')
    field.set(text)
    field.send_keys(:enter)
  end

  it 'comes with a reply, goes when somebody else writes, and moves to the next own message' do
    open_conversation
    expect(lines).to eq([])

    reply_with('Ich schaue es mir an')
    expect(page).to have_css('[data-conversation-after-send]', text: /\S/)
    first = ConversationPost.where(conversation_id: conversation.id).in_order.last
    expect(lines).to eq([line_for(first)])
    expect(page).to have_css("#conversation_post_#{first.id} [data-conversation-after-send]", text: line_for(first))
    expect(page).to have_css('[data-conversation-after-send-target="announcer"][aria-live="polite"]',
                             visible: :all, text: line_for(first))
    expect(page).to have_no_css('[data-conversation-after-send][aria-live]', visible: :all)
    expect(page).to have_css("#conversation_post_#{first.id} time",
                             exact_text: first.created_at.in_time_zone(ada.time_zone).strftime('%H:%M'))

    post_by(ben, 'Danke dir')
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 3)
    expect(page).to have_no_css('[data-conversation-after-send]', text: /\S/)
    expect(lines).to eq([''])
    expect(announced).to eq('')

    reply_with('Gern')
    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 4)
    second = ConversationPost.where(conversation_id: conversation.id).in_order.last
    expect(page).to have_css("#conversation_post_#{second.id} [data-conversation-after-send]", text: line_for(second))
    expect(lines).to eq(['', line_for(second)])
  end

  it 'stands under an own message that is still within its hour when the page opens, and goes at that time' do
    mine = post_by(ada, 'Schon geschrieben')
    ConversationPost.where(id: mine.id).update_all(created_at: Conversations::MailJob::AWAY_WAIT.ago + 3.seconds)
    mine.reload

    open_conversation
    expect(page).to have_css("#conversation_post_#{mine.id} [data-conversation-after-send]", text: line_for(mine))
    expect(announced).to eq('')

    expect(page).to have_no_css('[data-conversation-after-send]', text: /\S/, wait: 10)
  end

  it 'does not stand under an own message whose hour is over' do
    mine = post_by(ada, 'Gestern geschrieben')
    ConversationPost.where(id: mine.id).update_all(created_at: 2.hours.ago)

    open_conversation
    expect(page).to have_css("#conversation_post_#{mine.id}")

    expect(lines).to eq([''])
  end

  it 'stands under the own message on a phone' do
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride',
                                    width: 390, height: 844, deviceScaleFactor: 1, mobile: true)
    open_conversation(viewport: 'mobile')
    expect(page).to have_css('.mobile-bottom-bar')

    find_by_id('conversation_reply').set('Vom Telefon')
    click_button I18n.t('views.organisations.conversations.composer.submit')

    expect(page).to have_css('#conversation_posts [data-conversation-post]', count: 2)
    mine = ConversationPost.where(conversation_id: conversation.id).in_order.last
    expect(page).to have_css("#conversation_post_#{mine.id} [data-conversation-after-send]", text: line_for(mine))
  ensure
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
  end
end
