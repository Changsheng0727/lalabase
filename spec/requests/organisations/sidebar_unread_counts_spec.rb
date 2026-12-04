# frozen_string_literal: true

require 'rails_helper'

# What:  the two unread numbers of an organisation's navigation, as a page draws
#        them and as every answer that changes them writes them again: the
#        number at "Mitteilungen" (notifications) and the number at
#        "Nachrichten" (messages: one per conversation with something unread).
# Why:   a row about a conversation counted at "Mitteilungen", and "Nachrichten"
#        had no number. The split holds only in an organisation where
#        conversations are switched on. Switched off, there is one place and one
#        number, as before. Each of the two numbers has one permanent frame, and
#        one partial owns the streams that replace them, so every writer sends
#        both numbers or none.
# How:   one reader with four unread rows about tickets and two unread
#        conversations (the numbers differ from each other and from their sum),
#        in an organisation that is on and in one that is off; the page in
#        German and in English, then each writer's stream answer.
RSpec.describe 'The unread counts of the sidebar', :ci_guard, type: :request do
  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Süd GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }
  let(:stream_headers) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

  before do
    sign_in reader
    Prosopite.pause # the layout and the inbox repeat reads that are not this spec's
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  def join(org)
    in_org(org) do
      create(:membership, user: reader, organisation: org, role: create(:admin_role, organisation: org), active: true)
      create(:project, organisation: org)
    end
  end

  # Unread rows of the reader in `org`: `tickets` rows about tickets, and one
  # row per entry of `posts` about a conversation (the entry is the number of
  # posts folded into that row; the conversations come as pairs of row and
  # conversation).
  def mix_in(org, tickets: 4, posts: [1, 3])
    project = join(org)
    { project: project,
      tickets: unread_ticket_rows(recipient: reader, project: project, count: tickets),
      conversations: unread_conversation_rows(organisation: org, recipient: reader, author: author, posts: posts) }
  end

  def page_of(org, locale: 'de')
    get organisation_notifications_path(org, state_filters: ['unread'], locale: locale)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML5(response.body)
  end

  def conversations_href(org) = organisation_conversations_path(organisation_id: org.id)
  def notifications_href(org) = organisation_notifications_path(organisation_id: org.id)

  def listener(frame, name) = frame["data-notification-count-listener-#{name}-value"]
  def label_of(frame) = frame.at_css('[data-notification-count-listener-target="label"]')
  def pill_of(frame) = frame.at_css('[data-unread-marker="count"][data-notification-count-listener-target="indicator"]')
  def shown?(node) = node['class'].split.exclude?('hidden')

  # The words a count frame hands its listener, as the locale spells them: the
  # count stays a placeholder the listener fills in.
  def listener_words(key, locale)
    placeholder = '%{count}' # rubocop:disable Style/FormatStringToken -- filled in by the listener, not by Ruby
    %w[zero one other].map { |form| I18n.t("#{key}.#{form}", locale: locale, count: placeholder) }
  end

  describe 'the page where conversations are switched on' do
    {
      'de' => ['Mitteilungen', 'Nachrichten', 'Nachrichten, 2 Unterhaltungen mit ungelesenen Nachrichten'],
      'en' => ['Notifications', 'Messages', 'Messages, 2 conversations with unread messages']
    }.each do |locale, (notifications_word, messages_word, spoken)|
      it "shows the notifications at \"#{notifications_word}\" and the conversations at \"#{messages_word}\" (#{locale})" do
        mix_in(on)

        sidebar = page_of(on, locale: locale).at_css('#sidebar')
        bell = sidebar.at_css(%(a.sidebar-row[href="#{notifications_href(on)}"] turbo-frame#nav_notifications_count))
        chat = sidebar.at_css(%(a.sidebar-row[href="#{conversations_href(on)}"] turbo-frame#nav_messages_count))

        aggregate_failures do
          expect(bell).to be_present
          expect(bell['data-turbo-permanent']).to eq('true')
          expect(bell['data-controller']).to eq('notification-count-listener')
          expect(listener(bell, 'count')).to eq('4')
          expect(listener(bell, 'follows')).to be_nil
          expect(%w[zero-label one-label other-label].map { |name| listener(bell, name) })
            .to eq(listener_words('navigation.notifications_label', locale))
          expect(label_of(bell).text.strip).to eq(notifications_word)
          expect(pill_of(bell).text.strip).to eq('4')
          expect(shown?(pill_of(bell))).to be(true)

          expect(chat).to be_present
          expect(chat['data-turbo-permanent']).to eq('true')
          expect(chat['data-controller']).to eq('notification-count-listener')
          expect(listener(chat, 'count')).to eq('2')
          expect(listener(chat, 'follows')).to eq('messages')
          expect(listener(chat, 'include-count')).to eq('false')
          expect(%w[zero-label one-label other-label].map { |name| listener(chat, name) })
            .to eq(listener_words('navigation.messages_label', locale))
          # The eye reads the name and the number, a screen reader what the number counts.
          expect(chat.css('> span[aria-hidden="true"]').map { |span| span.text.strip }).to eq([messages_word, '2'])
          expect(label_of(chat).text.strip).to eq(spoken).and eq(I18n.t('navigation.messages_label', count: 2, locale: locale))
          expect(label_of(chat)['class'].split).to include('sr-only')
          expect(pill_of(chat).text.strip).to eq('2')
          expect(shown?(pill_of(chat))).to be(true)
        end
      end
    end

    it 'spells one conversation and none in both languages' do
      aggregate_failures do
        expect(I18n.t('navigation.messages_label', count: 1, locale: :de))
          .to eq('Nachrichten, 1 Unterhaltung mit ungelesenen Nachrichten')
        expect(I18n.t('navigation.messages_label', count: 1, locale: :en))
          .to eq('Messages, 1 conversation with unread messages')
        expect(I18n.t('navigation.messages_label', count: 0, locale: :de)).to eq('Nachrichten')
        expect(I18n.t('navigation.messages_label', count: 0, locale: :en)).to eq('Messages')
      end
    end

    it 'says one conversation in the words for one' do
      mix_in(on, tickets: 3, posts: [3])

      chat = page_of(on).at_css('#sidebar turbo-frame#nav_messages_count')

      expect(label_of(chat).text.strip).to eq(I18n.t('navigation.messages_label', count: 1, locale: :de))
      expect(pill_of(chat).text.strip).to eq('1')
    end

    it 'shows no number at zero, at either row' do
      join(on)

      sidebar = page_of(on).at_css('#sidebar')
      bell = sidebar.at_css('turbo-frame#nav_notifications_count')
      chat = sidebar.at_css('turbo-frame#nav_messages_count')

      aggregate_failures do
        expect(listener(bell, 'count')).to eq('0')
        expect(shown?(pill_of(bell))).to be(false)
        expect(listener(chat, 'count')).to eq('0')
        expect(shown?(pill_of(chat))).to be(false)
        expect(label_of(chat).text.strip).to eq(I18n.t('navigation.messages_label', count: 0, locale: :de))
      end
    end

    it 'carries both numbers in the hidden data frame' do
      mix_in(on)

      data = page_of(on).at_css('turbo-frame#notification_count_data')

      expect(data['data-controller']).to eq('notification-count-data')
      expect(data['data-notification-count-data-count-value']).to eq('4')
      expect(data['data-notification-count-data-messages-value']).to eq('2')
      expect(data['class'].split).to include('hidden')
    end
  end

  describe 'the page where conversations are switched off' do
    it 'has no "Nachrichten" row, and "Mitteilungen" shows everything the inbox counts' do
      mix_in(off)

      doc = page_of(off)
      sidebar = doc.at_css('#sidebar')
      bell = sidebar.at_css(%(a.sidebar-row[href="#{notifications_href(off)}"] turbo-frame#nav_notifications_count))
      data = doc.at_css('turbo-frame#notification_count_data')
      counted = in_org(off) { Notification.inbox_unread(reader, off).count }

      aggregate_failures do
        expect(counted).to eq(6)
        expect(listener(bell, 'count')).to eq('6')
        expect(pill_of(bell).text.strip).to eq('6')
        expect(doc.at_css('#nav_messages_count')).to be_nil
        expect(sidebar.at_css(%(a[href="#{conversations_href(off)}"]))).to be_nil
        expect(data['data-notification-count-data-count-value']).to eq('6')
        expect(data['data-notification-count-data-messages-value']).to eq('0')
      end
    end
  end

  # One partial owns the three streams (notifications/_unread_count_streams),
  # and every writer hands it both numbers, counted after its own change.
  describe 'the answer of every writer' do
    let(:mix) { mix_in(on) }

    # The frame each of the three streams puts in place. Each stream is a
    # replace whose template holds the frame as its one root: a replace swaps
    # the target for the root of what is rendered.
    def frames(body = response.body)
      streams = Nokogiri::HTML5.fragment(body)
      %w[nav_notifications_count nav_messages_count notification_count_data].to_h do |target|
        found = streams.css(%(turbo-stream[target="#{target}"]))
        expect(found.size).to eq(1), "expected one stream for #{target}, got #{found.size}"
        expect(found.first['action']).to eq('replace')
        roots = Nokogiri::HTML5.fragment(found.first.at_css('template').inner_html).element_children
        expect(roots.map { |root| [root.name, root['id']] }).to eq([['turbo-frame', target]])
        [target, roots.first]
      end
    end

    def expect_counts(notifications:, messages:, body: response.body)
      written = frames(body)
      bell = written.fetch('nav_notifications_count')
      chat = written.fetch('nav_messages_count')
      data = written.fetch('notification_count_data')

      aggregate_failures do
        expect(listener(bell, 'count')).to eq(notifications.to_s)
        expect(pill_of(bell).text.strip).to eq(notifications.to_s)
        expect(listener(chat, 'count')).to eq(messages.to_s)
        expect(pill_of(chat).text.strip).to eq(messages.to_s)
        expect(label_of(chat).text.strip).to eq(I18n.t('navigation.messages_label', count: messages, locale: :de))
        expect(data['data-notification-count-data-count-value']).to eq(notifications.to_s)
        expect(data['data-notification-count-data-messages-value']).to eq(messages.to_s)
      end
    end

    it 'the read of a conversation: one conversation less, the notifications as they were' do
      row, conversation = mix[:conversations].first
      post_id = in_org(on) { ConversationPost.where(conversation_id: conversation.id).pick(:id) }

      patch read_organisation_conversation_path(on, conversation), params: { up_to: post_id }, headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(row.reload.state).to eq('read')
      expect_counts(notifications: 4, messages: 1)
    end

    it 'a row action that reads a row about a ticket (mark_read)' do
      row = mix[:tickets].first

      patch mark_read_organisation_notification_path(on, row), headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(row.reload.state).to eq('read')
      expect_counts(notifications: 3, messages: 2)
    end

    it 'a row action that archives a row about a conversation (update)' do
      row, = mix[:conversations].last

      patch organisation_notification_path(on, row), params: { action_type: 'archive' }, headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(row.reload.state).to eq('archived')
      expect_counts(notifications: 4, messages: 1)
    end

    it 'the redraw of a row (row), which changes nothing' do
      row, = mix[:conversations].first

      get row_organisation_notification_path(on, row, state_filters: %w[read unread]), headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect_counts(notifications: 4, messages: 2)
    end

    it 'reading a selection (mark_all_read)' do
      rows = [mix[:tickets].first, mix[:conversations].first.first]

      patch mark_all_read_organisation_notifications_path(on), params: { ids: rows.map(&:id) }, headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(rows.map { |row| row.reload.state }).to eq(%w[read read])
      expect_counts(notifications: 3, messages: 1)
    end

    it 'archiving a selection (archive_all)' do
      rows = mix[:tickets].first(2)

      patch archive_all_organisation_notifications_path(on), params: { ids: rows.map(&:id) }, headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(rows.map { |row| row.reload.state }).to eq(%w[archived archived])
      expect_counts(notifications: 2, messages: 2)
    end

    it "the read of a ticket's notifications from the ticket view" do
      row = mix[:tickets].last

      patch organisation_project_ticket_notification_read_path(on, mix[:project], row.notifiable), headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(row.reload.state).to eq('read')
      expect_counts(notifications: 3, messages: 2)
    end

    it 'writes everything as notifications and no message where conversations are switched off' do
      rows = mix_in(off)

      patch mark_read_organisation_notification_path(off, rows[:tickets].first), headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(rows[:tickets].first.reload.state).to eq('read')
      expect_counts(notifications: 5, messages: 0)
    end

    # Turbo swaps the target of a replace for the root of the template. Applied
    # to the row of the page twice, as two answers in a row, the row keeps one
    # link, one icon and one frame, with the fresh number.
    it 'leaves one "Nachrichten" row with one frame after two answers' do
      row = mix[:tickets].first
      item = Nokogiri::HTML5.fragment(page_of(on).at_css('#sidebar turbo-frame#nav_messages_count').ancestors('li').first.to_html)
      expect(item.css('i.bi-chat').size).to eq(1)

      patch mark_read_organisation_notification_path(on, row), headers: stream_headers
      expect(response).to have_http_status(:ok)
      2.times do
        fresh = frames.fetch('nav_messages_count')
        item.at_css('#nav_messages_count').replace(fresh.dup)
      end

      aggregate_failures do
        expect(item.css('i.bi-chat').size).to eq(1)
        expect(item.css('a').size).to eq(1)
        expect(item.css('turbo-frame#nav_messages_count').size).to eq(1)
        expect(pill_of(item.at_css('#nav_messages_count')).text.strip).to eq('2')
      end
    end
  end

  # Below 1024 px the phone shell stands on every page of an organisation: the
  # bottom bar with "Mitteilungen" and "Mehr", and the "Mehr" page with the row
  # "Nachrichten".
  describe 'the phone' do
    def bar_of(org, locale: 'de')
      get organisation_mobile_more_path(org, locale: locale)
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML5(response.body)
    end

    def bar_link(doc, href) = doc.at_css(%(.mobile-bottom-links a[href="#{href}"]))
    def dot_of(link) = link.at_css('[data-notification-count-listener-target="dot"]')

    it 'counts only notifications at "Mitteilungen" in the bar' do
      mix_in(on)

      inbox = bar_link(bar_of(on), organisation_notifications_path(on))

      aggregate_failures do
        expect(inbox['data-controller']).to eq('notification-count-listener')
        expect(listener(inbox, 'count')).to eq('4')
        expect(listener(inbox, 'follows')).to be_nil
        expect(inbox.at_css('[data-unread-marker="count"]').text.strip).to eq('4')
        expect(inbox['aria-label']).to eq("#{I18n.t('navigation.notifications_label', count: 4, locale: :de)} (4)")
      end
    end

    { 'de' => 'Mehr, ungelesene Nachrichten', 'en' => 'More, unread messages' }.each do |locale, spoken|
      it "puts a dot on \"Mehr\" while a conversation has something unread, and says so (#{locale})" do
        mix_in(on)

        more = bar_link(bar_of(on, locale: locale), organisation_mobile_more_path(on))
        dot = dot_of(more)

        aggregate_failures do
          expect(dot).to be_present
          expect(dot['class'].split).to include('h-1.5', 'w-1.5', 'rounded-full', 'bg-info')
          expect(shown?(dot)).to be(true)
          expect(dot['aria-hidden']).to eq('true')
          expect(dot.text.strip).to eq('')
          expect(more['aria-label']).to eq(spoken).and eq(I18n.t('mobile.more_unread_messages', locale: locale))
          expect(more['data-controller']).to eq('notification-count-listener')
          expect(listener(more, 'follows')).to eq('messages')
          expect(listener(more, 'count')).to eq('2')
          expect(listener(more, 'include-count')).to eq('false')
          expect(%w[zero-label one-label other-label].map { |name| listener(more, name) })
            .to eq([I18n.t('mobile.more', locale: locale), spoken, spoken])
        end
      end
    end

    it 'keeps the dot out of sight at zero, ready for the live count' do
      mix_in(on, posts: [])

      more = bar_link(bar_of(on), organisation_mobile_more_path(on))

      aggregate_failures do
        expect(dot_of(more)).to be_present
        expect(shown?(dot_of(more))).to be(false)
        expect(listener(more, 'count')).to eq('0')
        expect(more['aria-label']).to eq(I18n.t('mobile.more', locale: :de))
      end
    end

    it 'has no dot where conversations are switched off, and "Mitteilungen" counts everything' do
      mix_in(off)

      doc = bar_of(off)
      more = bar_link(doc, organisation_mobile_more_path(off))
      inbox = bar_link(doc, organisation_notifications_path(off))

      aggregate_failures do
        expect(more).to be_present
        expect(more.text.strip).to eq(I18n.t('mobile.more', locale: :de))
        expect(dot_of(more)).to be_nil
        expect(more['data-controller']).to be_nil
        expect(more['aria-label']).to be_nil
        expect(inbox.at_css('[data-unread-marker="count"]').text.strip).to eq('6')
      end
    end

    def messages_row(doc, org) = doc.at_css(%(.mobile-menu-list a[href="#{organisation_conversations_path(org)}"]))

    # The row follows the live count of the messages, like the dot in the bar
    # below it: the link says what the number counts, the pill shows it.
    { 'de' => 'Nachrichten, 2 Unterhaltungen mit ungelesenen Nachrichten',
      'en' => 'Messages, 2 conversations with unread messages' }.each do |locale, spoken|
      it "shows the number of conversations at the row of the \"Mehr\" page, and the link says what it counts (#{locale})" do
        mix_in(on)

        row = messages_row(bar_of(on, locale: locale), on)
        pill = row.at_css('[data-unread-marker="count"][data-notification-count-listener-target="indicator"]')

        aggregate_failures do
          expect(row.at_css('span').text.strip).to eq(I18n.t('navigation.conversations', locale: locale))
          expect(pill.text.strip).to eq('2')
          expect(shown?(pill)).to be(true)
          expect(pill['aria-hidden']).to eq('true')
          expect(row['aria-label']).to eq(spoken).and eq(I18n.t('navigation.messages_label', count: 2, locale: locale))
          expect(row['data-controller']).to eq('notification-count-listener')
          expect(listener(row, 'follows')).to eq('messages')
          expect(listener(row, 'count')).to eq('2')
          expect(listener(row, 'include-count')).to eq('false')
          expect(%w[zero-label one-label other-label].map { |name| listener(row, name) })
            .to eq(listener_words('navigation.messages_label', locale))
        end
      end
    end

    it 'shows no number at the row of the "Mehr" page at zero' do
      mix_in(on, posts: [])

      row = messages_row(bar_of(on), on)

      aggregate_failures do
        expect(row.at_css('span').text.strip).to eq(I18n.t('navigation.conversations', locale: :de))
        expect(shown?(row.at_css('[data-unread-marker="count"]'))).to be(false)
        expect(listener(row, 'count')).to eq('0')
        expect(row['aria-label']).to eq('Nachrichten')
      end
    end

    it 'has no row for the messages on the "Mehr" page where conversations are switched off' do
      mix_in(off)

      doc = bar_of(off)

      expect(doc.at_css('.mobile-menu-list')).to be_present
      expect(messages_row(doc, off)).to be_nil
    end
  end
end
