# frozen_string_literal: true

require 'rails_helper'

# What:  the two lists of the notifications (the inbox of an organisation and the
#        inbox above the organisations), the numbers at "Ungelesen" and the
#        actions on "everything", for a reader who also has a row about a
#        conversation.
# Why:   where conversations are switched on in an organisation, a conversation
#        has a place of its own ("Nachrichten") with a count of its own. Its row
#        stood among the notifications as well: the same message in two places,
#        counted twice, and "mark all as read" read a message nobody had been
#        shown. Where conversations are off there is one place, and the row
#        stays in it, named by its event.
# How:   one reader with an unread row about a ticket and an unread row about a
#        conversation, in an organisation that is on and in one that is off (the
#        organisation's own switch, the variable of the instance unset). Every
#        claim that a row is gone stands beside a row that is there.
RSpec.describe 'The inbox lists without the rows of conversations', :ci_guard, :real_transactions, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Sued GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user, first_name: 'Wilhelmine', last_name: 'Zeisig') }
  let(:stream_headers) { { 'Accept' => 'text/vnd.turbo-stream.html' } }
  let(:json_headers) { { 'Accept' => 'application/json' } }
  let(:event_title) { I18n.t('views.organisations.notifications.event_short.conversation_posted') }
  let(:every_state) { Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all') }

  # The period headings are the reader's days (Berlin), and the factory writes a row
  # an hour ago: in the first hour after a Berlin midnight that row is yesterday's,
  # and the headings here read "yesterday" where they expect "today" (the guards job
  # was red that way on 2026-12-07 at 00:05). Noon in Berlin, a Wednesday.
  around { |example| travel_to(Time.utc(2026, 12, 9, 11)) { example.run } }

  before do
    switch_conversations(on: false)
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
      create(:project, organisation: org, name: "Lager #{org.name}")
    end
  end

  # One unread row about a ticket (today) and one unread row about a conversation
  # (weeks ago, so it stands under a period heading of its own).
  def mix_in(org, tickets: 1, conversation_at: 40.days.ago)
    project = join(org)
    ticket_rows = unread_ticket_rows(recipient: reader, project: project, count: tickets)
    conversation_row, conversation = conversation_notification_row(
      organisation: org, recipient: reader, author: author, title: 'Budget-Giraffe', at: conversation_at
    )
    { project: project, tickets: ticket_rows, ticket: ticket_rows.first,
      conversation_row: conversation_row, conversation: conversation }
  end

  def html(response_body) = Nokogiri::HTML5(response_body)

  def inbox_of(org, **params)
    get organisation_notifications_path(org, state_filters: every_state, **params)
    expect(response).to have_http_status(:ok)
    html(response.body)
  end

  def inbox_above(**params)
    get all_inboxes_path(state_filters: every_state, **params)
    expect(response).to have_http_status(:ok)
    html(response.body)
  end

  def listed_ids(doc) = doc.css('.inbox-row').pluck('data-notification-id')
  def checkbox_ids(doc) = doc.css('.inbox-row__check').pluck('data-notification-id')
  def headings(doc) = doc.css('h2.inbox-period').pluck('data-date-header')
  def pill(doc) = doc.at_css('#inbox_unread_count').text.strip
  def title_of(doc, row) = doc.at_css(%(.inbox-row[data-notification-id="#{row.id}"] .inbox-row__title)).text.strip

  def stream_pill(body)
    html(body).at_css('turbo-stream[target="inbox_unread_count"] template').inner_html
              .then { |markup| Nokogiri::HTML5.fragment(markup).at_css('#inbox_unread_count').text.strip }
  end

  def state_of(row) = ActsAsTenant.without_tenant { Notification.find(row.id).state }

  describe 'the inbox of an organisation where conversations are on' do
    %w[grouped chronological].each do |view_mode|
      it "lists the ticket and no row about the conversation (#{view_mode})" do
        mix = mix_in(on)

        doc = inbox_of(on, view_mode: view_mode)

        aggregate_failures do
          expect(listed_ids(doc)).to eq([mix[:ticket].id])
          expect(checkbox_ids(doc)).to eq([mix[:ticket].id])
          expect(response.body).not_to include(mix[:conversation_row].id)
          expect(response.body).not_to include('Budget-Giraffe')
        end
      end
    end

    it 'draws no period heading for the row that is gone' do
      mix_in(on)

      expect(headings(inbox_of(on))).to eq(['today'])
    end

    it 'finds the row by no search: not its author, not its title, not its event' do
      mix = mix_in(on)
      ticket_title = in_org(on) { mix[:ticket].notifiable.title }

      aggregate_failures do
        ['Zeisig', 'Budget-Giraffe', event_title].each do |words|
          doc = inbox_of(on, search: words)
          expect(listed_ids(doc)).to eq([]), "search for #{words.inspect}"
          expect(doc.at_css('.inbox-empty')).to be_present
        end
        expect(listed_ids(inbox_of(on, search: ticket_title))).to eq([mix[:ticket].id])
      end
    end

    it 'shows an empty list, not a hidden row, to a reader whose only row is about a conversation' do
      join(on)
      conversation_notification_row(organisation: on, recipient: reader, author: author, title: 'Budget-Giraffe')

      doc = inbox_of(on)

      expect(listed_ids(doc)).to eq([])
      expect(doc.at_css('.inbox-empty')).to be_present
      expect(pill(doc)).to eq('')
    end

    it 'counts at "Ungelesen" what the list shows, on the page and in stats' do
      mix_in(on, tickets: 3)

      doc = inbox_of(on)
      get stats_organisation_notifications_path(on), headers: json_headers

      aggregate_failures do
        expect(pill(doc)).to eq('3')
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include('total_count' => 3, 'unread_count' => 3, 'read_count' => 0,
                                                'archived_count' => 0, 'recent_count' => 3)
      end
    end

    it 'writes the number of the list into the pill after an action on a row' do
      mix = mix_in(on, tickets: 3)

      patch mark_read_organisation_notification_path(on, mix[:ticket]), headers: stream_headers

      expect(response).to have_http_status(:ok)
      expect(state_of(mix[:ticket])).to eq('read')
      expect(stream_pill(response.body)).to eq('2')
    end
  end

  describe 'the inbox of an organisation where conversations are off' do
    %w[grouped chronological].each do |view_mode|
      it "lists the row about the conversation, named by its event (#{view_mode})" do
        mix = mix_in(off)

        doc = inbox_of(off, view_mode: view_mode)

        aggregate_failures do
          expect(listed_ids(doc)).to eq([mix[:ticket].id, mix[:conversation_row].id])
          expect(checkbox_ids(doc)).to eq([mix[:ticket].id, mix[:conversation_row].id])
          expect(title_of(doc, mix[:conversation_row])).to eq(event_title)
          expect(response.body).not_to include('Budget-Giraffe')
        end
      end
    end

    it 'keeps the period heading, the search and both numbers' do
      mix = mix_in(off, tickets: 3)

      doc = inbox_of(off)
      found = inbox_of(off, search: 'Zeisig')
      get stats_organisation_notifications_path(off), headers: json_headers

      aggregate_failures do
        expect(headings(doc)).to eq(%w[today older])
        expect(pill(doc)).to eq('4')
        expect(listed_ids(found)).to eq([mix[:conversation_row].id])
        expect(response.parsed_body).to include('total_count' => 4, 'unread_count' => 4)
      end
    end
  end

  describe 'the actions on everything, in the inbox of an organisation' do
    def read_conversation_row(org)
      row, = conversation_notification_row(organisation: org, recipient: reader, author: author, title: 'Budget-Giraffe gelesen')
      row.update_columns(state: 'read', read_at: 1.hour.ago)
      row
    end

    def read_ticket_row(mix)
      row = unread_ticket_rows(recipient: reader, project: mix[:project], count: 1).first
      row.update_columns(state: 'read', read_at: 1.hour.ago)
      row
    end

    it 'mark all as read reads the ticket and leaves the conversation unread where on' do
      mix = mix_in(on)

      patch mark_all_read_organisation_notifications_path(on), headers: stream_headers

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(state_of(mix[:ticket])).to eq('read')
        expect(state_of(mix[:conversation_row])).to eq('queued')
        expect(stream_pill(response.body)).to eq('')
      end
    end

    it 'mark all as read reads the conversation as well where off' do
      mix = mix_in(off)

      patch mark_all_read_organisation_notifications_path(off), headers: stream_headers

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(state_of(mix[:ticket])).to eq('read')
        expect(state_of(mix[:conversation_row])).to eq('read')
        expect(stream_pill(response.body)).to eq('')
      end
    end

    it 'archive all archives the read ticket and leaves both conversation rows where on' do
      mix = mix_in(on)
      read_ticket = read_ticket_row(mix)
      read_conversation = read_conversation_row(on)

      patch archive_all_organisation_notifications_path(on), headers: stream_headers

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(state_of(read_ticket)).to eq('archived')
        expect(state_of(read_conversation)).to eq('read')
        expect(state_of(mix[:conversation_row])).to eq('queued')
        expect(state_of(mix[:ticket])).to eq('queued')
        expect(stream_pill(response.body)).to eq('1')
      end
    end

    it 'archive all archives the read conversation row as well where off' do
      mix = mix_in(off)
      read_ticket = read_ticket_row(mix)
      read_conversation = read_conversation_row(off)

      patch archive_all_organisation_notifications_path(off), headers: stream_headers

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(state_of(read_ticket)).to eq('archived')
        expect(state_of(read_conversation)).to eq('archived')
        expect(state_of(mix[:conversation_row])).to eq('queued')
        expect(stream_pill(response.body)).to eq('2')
      end
    end

    # A group is the rows of one group key. No fanout puts a ticket and a
    # conversation into one group; the rows share a key here so that one
    # request meets both.
    def one_group(mix)
      key = mix[:conversation_row].group_key
      mix[:ticket].update_columns(group_key: key, group_count: 2)
      mix[:conversation_row].update_columns(group_count: 2)
    end

    it 'mark group read reads the ticket of the group and leaves the conversation unread where on' do
      mix = mix_in(on)
      one_group(mix)

      patch mark_group_read_organisation_notification_path(on, mix[:ticket]), headers: json_headers

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include('success' => true)
        expect(state_of(mix[:ticket])).to eq('read')
        expect(state_of(mix[:conversation_row])).to eq('queued')
      end
    end

    it 'mark group read reads the whole group where off' do
      mix = mix_in(off)
      one_group(mix)

      patch mark_group_read_organisation_notification_path(off, mix[:ticket]), headers: json_headers

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(state_of(mix[:ticket])).to eq('read')
        expect(state_of(mix[:conversation_row])).to eq('read')
      end
    end

    it 'mark group read asked of a single conversation row leaves it unread where on, and reads it where off' do
      on_mix = mix_in(on)
      off_mix = mix_in(off)

      patch mark_group_read_organisation_notification_path(on, on_mix[:conversation_row]), headers: json_headers
      on_answer = [response.status, response.parsed_body['marked_count']]
      patch mark_group_read_organisation_notification_path(off, off_mix[:conversation_row]), headers: json_headers
      off_answer = [response.status, response.parsed_body['marked_count']]

      aggregate_failures do
        expect(on_answer).to eq([200, 0])
        expect(state_of(on_mix[:conversation_row])).to eq('queued')
        expect(off_answer).to eq([200, 1])
        expect(state_of(off_mix[:conversation_row])).to eq('read')
      end
    end
  end

  describe 'the inbox above the organisations' do
    def level_count(doc, org)
      link = doc.at_css(%(#all_inboxes_nav a[href="#{organisation_root_path(organisation_id: org.id)}"]))
      link.at_css('[data-unread-marker="count"]')&.text.to_s.strip
    end

    def organisation_options(doc) = doc.css('#inbox-organisation option').map { |option| option.text.strip }

    def stamp
      Notifications::InboxQuery.stamp(user: reader, reach: PersonalAccessToken::Reach.for_person(reader))
    end

    %w[grouped chronological].each do |view_mode|
      it "lists the conversation row of the organisation that is off, and not the one of the organisation that is on (#{view_mode})" do
        on_mix = mix_in(on)
        off_mix = mix_in(off)

        doc = inbox_above(view_mode: view_mode)

        aggregate_failures do
          expect(listed_ids(doc)).to contain_exactly(on_mix[:ticket].id, off_mix[:ticket].id, off_mix[:conversation_row].id)
          expect(checkbox_ids(doc)).to match_array(listed_ids(doc))
          expect(title_of(doc, off_mix[:conversation_row])).to eq(event_title)
          expect(response.body).not_to include(on_mix[:conversation_row].id)
          expect(response.body).not_to include('Budget-Giraffe')
        end
      end
    end

    it 'narrowed to the organisation that is on, lists its ticket alone, under one heading' do
      on_mix = mix_in(on)
      mix_in(off)

      doc = inbox_above(org: on.id)

      aggregate_failures do
        expect(listed_ids(doc)).to eq([on_mix[:ticket].id])
        expect(headings(doc)).to eq(['today'])
        expect(pill(doc)).to eq('1')
      end
    end

    it 'finds the row of the organisation that is off by its author, and never the other one' do
      on_mix = mix_in(on)
      off_mix = mix_in(off)

      doc = inbox_above(search: 'Zeisig')

      expect(listed_ids(doc)).to eq([off_mix[:conversation_row].id])
      expect(response.body).not_to include(on_mix[:conversation_row].id)
    end

    it 'counts at "Ungelesen" what the list shows, while the level rows count both' do
      mix_in(on, tickets: 3)
      mix_in(off, tickets: 2)

      doc = inbox_above

      aggregate_failures do
        expect(pill(doc)).to eq('6') # 3 tickets where on; 2 tickets and the conversation where off
        expect(level_count(doc, on)).to eq('4') # 3 notifications + 1 message
        expect(level_count(doc, off)).to eq('3')
        expect(organisation_options(doc)).to include('Nord GmbH (3)', 'Sued GmbH (3)')
      end
    end

    it 'writes the same numbers with the live redraw' do
      mix_in(on, tickets: 3)
      mix_in(off, tickets: 2)

      get all_inboxes_path(state_filters: every_state), headers: stream_headers
      expect(response).to have_http_status(:ok)
      nav = html(html(response.body).at_css('turbo-stream[target="all_inboxes_nav"] template').inner_html)

      aggregate_failures do
        expect(stream_pill(response.body)).to eq('6')
        expect(level_count(nav, on)).to eq('4')
        expect(level_count(nav, off)).to eq('3')
      end
    end

    it 'counts both in the switcher of another organisation' do
      mix_in(on, tickets: 3)
      mix_in(off, tickets: 2)

      doc = inbox_of(off)

      aggregate_failures do
        expect(doc.at_css("#org_attention_count_#{on.id}").text.strip).to eq('4')
        expect(pill(doc)).to eq('3')
      end
    end

    # The stamp says whether a list of the page could show something new. The
    # page draws it and Notifications::UnreadSignals sends it: both ask the
    # same method, so the two cannot disagree about a message.
    it 'does not move the stamp for a message where on, and moves it where off' do
      mix_in(on)
      mix_in(off)
      before_any = stamp

      conversation_notification_row(organisation: on, recipient: reader, author: author, title: 'Noch eine Giraffe')
      after_on = stamp
      get all_inboxes_path(state_filters: every_state), headers: stream_headers
      drawn = response.headers['X-Inbox-Stamp']
      conversation_notification_row(organisation: off, recipient: reader, author: author, title: 'Noch eine Giraffe')
      after_off = stamp

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(after_on).to eq(before_any)
        expect(drawn).to eq(before_any)
        expect(after_off).not_to eq(before_any)
      end
    end

    it 'moves the stamp for a notification where on' do
      mix = mix_in(on)
      mix_in(off)
      before_any = stamp

      unread_ticket_rows(recipient: reader, project: mix[:project], count: 1)

      expect(stamp).not_to eq(before_any)
    end

    # The person is a member of three organisations in both runs; what differs is
    # in how many of them conversations are on. Which organisations are on is
    # read from the organisations the page has loaded anyway, so one that is on
    # costs no statement.
    it 'reads no more for three organisations that are on than for one' do
      third = create(:organisation, name: 'West GmbH')
      [on, off, third].each { |org| mix_in(org) }
      statements = lambda do
        get all_inboxes_path(state_filters: every_state) # warm-up: caches of the first request
        capture_sql { get all_inboxes_path(state_filters: every_state) }.size
      end

      one_on = statements.call
      rows_with_one = listed_ids(html(response.body)).size
      [off, third].each { |org| org.update!(conversations_enabled: true) }
      three_on = statements.call
      rows_with_three = listed_ids(html(response.body)).size

      puts "QUERIES inbox organisations=1: #{one_on}"
      puts "QUERIES inbox organisations=3: #{three_on}"
      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(rows_with_one).to eq(5) # three tickets, two conversation rows
        expect(rows_with_three).to eq(3)
        expect(three_on).to be <= one_on
      end
    end
  end
end
