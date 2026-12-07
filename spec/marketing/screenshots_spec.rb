# frozen_string_literal: true

require 'rails_helper'

# The product screenshots for the project website.
#
# Not a test. Excluded from every normal run and from the CI; run it on purpose:
#
#   MARKETING_SCREENSHOTS=1 bundle exec rspec spec/marketing/screenshots_spec.rb
#
# It builds the Nordlicht fiction (Lalabase::Demo::World, the same world as the
# public demo) in the test database, freezes the clock and saves
# one picture per motif and language to tmp/screenshots/marketing/<locale>/. The
# website imports them from there; what its rows show also comes as <motif>_phone, a
# detail taken in the app's phone layout. The README shows four English ones, copied by hand
# to .github/readme/ (ticket_assistant, meeting_assistant, board, time, with dashes for
# underscores); copy them again after a new run, then redraw the framed tiles of the
# README's gallery with `bundle exec ruby script/readme_gallery`.
#
# It fails loudly when a screen changes shape (a selector it waits for is gone), which
# is the point: a stale picture on the website is worse than a red run.
module MarketingScreenshots
  # A Wednesday morning: the week columns of the time list show Monday to today.
  NOW = Time.zone.local(2026, 10, 14, 10, 30)
  # The assistant shows without a real model behind it: the answer in the pictures
  # is stored, and a key that is never called only switches the panel on.
  ORGANISATION = { ai_enabled: true, assistant_enabled: true, ai_provider: 'openai',
                   ai_access_token: 'sk-fiction-0000000000000000' }.freeze
  OUTPUT = Rails.root.join('tmp/screenshots/marketing')
  # Wide enough that the ticket list shows names and dates in full.
  WIDTH = 1600
  HEIGHT = 1000
  # The window for pictures that end up in a tile: the list fills less width.
  TILE_WIDTH = 1100
  # The window for the README pictures with the assistant open. GitHub shows a picture
  # about 840 px wide; from a 1600 px window its text came out too small to read.
  README_WIDTH = 1280
  # The window for the pictures of the website's updates pages (/de/updates): one per
  # entry that shows a screen, opened under its explanation, about 760 px wide there.
  UPDATE_WIDTH = 1280
  UPDATE_HEIGHT = 800
  # The screen for the pictures the website shows on a phone, where a desktop picture
  # shrinks to a fraction of its width and its text can no longer be read. A large
  # phone, emulated: Chrome keeps a window at least 500 px wide.
  PHONE_WIDTH = 430
  PHONE_HEIGHT = 932
  # A phone picture stands in a row of a long page and may not stretch it: at most
  # about four thirds of its width.
  PHONE_MAX_HEIGHT = 580
  CLIP_MARGIN = 16
  # The assistant's collapsed state hovers over the bottom of every page. A picture
  # ends above it.
  CAPSULE = '#assistant_panel input[placeholder]'
  # The visible column of the open assistant. #assistant_panel itself spans the page.
  PANEL = '#assistant_panel [data-assistant-panel-target="panel"]'

  def self.chrome_options
    options = Selenium::WebDriver::Chrome::Options.new
    options.add_argument('--headless=new')
    options.add_argument('--no-sandbox')
    options.add_argument('--disable-dev-shm-usage')
    options.add_argument('--disable-gpu')
    options.add_argument('--hide-scrollbars')
    options.add_argument("--window-size=#{WIDTH},#{HEIGHT}")
    # Twice the pixels, so the pictures stay sharp on a high-density screen.
    options.add_argument('--force-device-scale-factor=2')
    LocalChrome.apply_binary(options)
  end
end

Capybara.register_driver :marketing_chrome do |app|
  Capybara::Selenium::Driver.new(app, browser: :chrome, options: MarketingScreenshots.chrome_options)
end

# The phone pictures get a browser of their own that is a phone from the start. Chrome
# keeps a window at least 500 px wide, and a phone emulated in the browser of the other
# pictures would have to be taken down again after every one of them.
Capybara.register_driver :marketing_phone_chrome do |app|
  options = MarketingScreenshots.chrome_options
  options.add_emulation(device_metrics: { width: MarketingScreenshots::PHONE_WIDTH,
                                          height: MarketingScreenshots::PHONE_HEIGHT, pixelRatio: 2 })
  Capybara::Selenium::Driver.new(app, browser: :chrome, options:)
end

RSpec.describe 'Marketing screenshots', :marketing_screenshots, type: :system do
  include ActiveSupport::Testing::TimeHelpers

  before do
    driven_by :marketing_chrome
    # The browser outlives the example: without this, the narrower window of the
    # assistant picture stays for every picture after it.
    page.driver.browser.manage.window.resize_to(MarketingScreenshots::WIDTH, MarketingScreenshots::HEIGHT)
    Prosopite.pause
    travel_to MarketingScreenshots::NOW
    set_browser_clock
  end

  after { Prosopite.resume }

  # The server lives at NOW (travel_to), the browser would live today: the session
  # check compares the two and calls the session expired, and every "2 days ago"
  # rendered in the browser would be off. This sets the browser's clock to NOW on
  # every page before any script of the page runs.
  def set_browser_clock
    real_ms = Process.clock_gettime(Process::CLOCK_REALTIME, :millisecond)
    offset = (MarketingScreenshots::NOW.to_f * 1000).to_i - real_ms
    page.driver.browser.execute_cdp('Page.addScriptToEvaluateOnNewDocument', source: <<~JS)
      (() => {
        const RealDate = Date
        const offset = #{offset}
        class ShiftedDate extends RealDate {
          constructor(...args) { args.length ? super(...args) : super(RealDate.now() + offset) }
          static now() { return RealDate.now() + offset }
        }
        globalThis.Date = ShiftedDate
      })()
    JS
  end

  # Saves the window from the top down to `until_bottom_of` (plus a margin), or down
  # to the assistant capsule when no element is named. `clip_to` narrows the picture to
  # the left, right and top edge of one element, or of several taken together: a tile on the website is a third of the
  # page wide, and the whole window shrunk to that is unreadable. `from_left_of` cuts
  # away everything left of one element (the sidebar beside the assistant).
  def capture(locale, motif, until_bottom_of: nil, clip_to: nil, from_left_of: nil,
              margin: MarketingScreenshots::CLIP_MARGIN)
    save_picture(locale, motif) do |window_width, window_height|
      left, top, right = picture_columns(window_width, clip_to:, from_left_of:, margin:)
      [left, top, right, [picture_bottom(until_bottom_of), window_height].min]
    end
  end

  # A picture for a phone: the whole width of the window, from the top of `from` to the
  # bottom of `to`, so it begins and ends at a seam of the layout and never inside a
  # line of text. `above` and `below` are the room left around the two; a bar that
  # spans the window gets none above, or the edge of the bar over it shows as a stripe.
  # Fails when the picture would come out taller than PHONE_MAX_HEIGHT.
  def capture_phone(locale, motif, from:, to:, above: 0, below: 8)
    save_picture(locale, motif) do |window_width, window_height|
      top = box(from)['top'] - above
      bottom = box(to)['bottom'] + below
      expect(bottom - top).to be <= MarketingScreenshots::PHONE_MAX_HEIGHT
      expect(bottom).to be <= window_height
      [0, top, window_width, bottom]
    end
  end

  # Takes the window and keeps the area the block names as [left, top, right, bottom], in
  # CSS pixels; the block gets the window's width and height in the same unit. The
  # window is taken whole and cut with libvips, which the core already carries for
  # Active Storage.
  def save_picture(locale, motif)
    dir = MarketingScreenshots::OUTPUT.join(locale.to_s)
    FileUtils.mkdir_p(dir)
    window = dir.join("#{motif}.window.png")
    settle
    page.driver.browser.save_screenshot(window.to_s)

    image = Vips::Image.new_from_file(window.to_s)
    scale = image.width.to_f / page.evaluate_script('window.innerWidth')
    left, top, right, bottom = yield(image.width / scale, image.height / scale)
    area = [left, top, right - left, bottom - top].map { |value| (value * scale).round }
    image.crop(*area).write_to_file(dir.join("#{motif}.png").to_s)
  ensure
    FileUtils.rm_f(window) if window
  end

  def picture_columns(window_width, clip_to:, from_left_of:, margin:)
    return clip_area(clip_to, window_width, margin) if clip_to
    return [box(from_left_of)['left'], 0, window_width] if from_left_of

    [0, 0, window_width]
  end

  # The edges of the elements plus a margin, so text does not end flush at the cut.
  def clip_area(selectors, window_width, margin)
    boxes = Array(selectors).map { box(_1) }
    left = boxes.map { _1['left'] }.min
    top = boxes.map { _1['top'] }.min
    right = boxes.map { _1['right'] }.max
    [[left - margin, 0].max, [top - margin, 0].max, [right + margin, window_width].min]
  end

  def box(selector) = page.evaluate_script("document.querySelector(#{selector.to_json}).getBoundingClientRect().toJSON()")

  # Waits until no transition or animation runs (the assistant expands with one), so a
  # second run takes the same picture.
  def settle
    Timeout.timeout(5) do
      sleep 0.05 until page.evaluate_script('document.getAnimations().every((a) => a.playState !== "running")')
    end
    sleep 0.2
  end

  # The sources of the answer in the open panel, unfolded.
  def open_citations(count)
    find('#assistant_panel [data-testid="citation-list"] summary').click
    expect(page).to have_css('#assistant_panel [data-testid="citation-row"]', count: count)
  end

  def picture_bottom(selector)
    if selector
      box(selector)['bottom'] + 32
    else
      capsule = page.evaluate_script(<<~JS)
        (() => { const el = document.querySelector(#{MarketingScreenshots::CAPSULE.to_json}); return el && el.closest('form, div').getBoundingClientRect().top })()
      JS
      (capsule || page.evaluate_script('window.innerHeight')) - 16
    end
  end

  # The window of the pictures of the website's updates pages and of the user help.
  def use_update_window
    page.driver.browser.manage.window.resize_to(MarketingScreenshots::UPDATE_WIDTH, MarketingScreenshots::UPDATE_HEIGHT)
  end

  def succeed(result)
    raise result.errors.to_sentence unless result.success?

    result.resource
  end

  # The owner of the organisation sees what the signed-in person of the world does not:
  # the people directory, the management area.
  def sign_in_as_owner
    sign_out world.signed_in
    sign_in world.person(Lalabase::Demo::Fiction::OWNER)
  end

  # Writes at `time` and comes back to the moment of the picture, so what is written
  # (the messages of a conversation, a comment) carries the minute it was written.
  def at(time)
    travel_to(time)
    yield
  ensure
    travel_to(MarketingScreenshots::NOW)
  end

  %i[de en].each do |locale|
    context "in #{locale}" do
      let(:world) do
        Lalabase::Demo::World.new(locale:, now: MarketingScreenshots::NOW,
                                  organisation: MarketingScreenshots::ORGANISATION).build
      end

      before do
        ActsAsTenant.current_tenant = world.organisation
        sign_in world.signed_in
      end

      it 'takes the ticket list' do
        visit organisation_project_tickets_path(world.organisation, world.project(:deichblick))
        expect(page).to have_text(Lalabase::Demo::Fiction::TICKETS.last.fetch(locale))
        capture(locale, :tickets)
      end

      # A narrower window and only the list, without the sidebar: the picture sits in
      # a tile on the website.
      it 'takes the time list' do
        page.driver.browser.manage.window.resize_to(MarketingScreenshots::TILE_WIDTH, MarketingScreenshots::HEIGHT)
        visit organisation_time_sessions_path(world.organisation, date_range: 'this_week')
        expect(page).to have_text(Lalabase::Demo::Fiction::TICKETS[3].fetch(locale))
        capture(locale, :time, clip_to: '#timeSessions')
      end

      # The note the assistant cites, open next to the list.
      it 'takes the knowledge list with an open note' do
        visit organisation_project_knowledge_index_path(world.organisation, world.project(:deichblick),
                                                        note_id: world.notes.first.id)
        content = Lalabase::Demo::Fiction::NOTES.first[:content].fetch(locale)
        last_line = Nokogiri::HTML.fragment(Lalabase::Demo::Fiction.dated(content, locale, MarketingScreenshots::NOW))
                                  .css('p').last.text
        expect(page).to have_text(last_line)
        expect(page).to have_no_css('.layout.hide-content')
        capture(locale, :knowledge, clip_to: 'main.column.content', until_bottom_of: '#note-header')
      end

      # The weekly call with Deichblick, open next to the list: who took part, the AI
      # summary with the tasks it found, the transcript under it. The detail column
      # only, down to the assistant capsule: on the website the picture stands in a row
      # beside its text, like the note above.
      it 'takes a meeting with its summary' do
        meeting = world.meetings.fetch(Lalabase::Demo::Fiction::MEETING_QUESTION[:meeting])
        visit organisation_project_meeting_path(world.organisation, meeting.project, meeting)
        expect(page).to have_css("##{ActionView::RecordIdentifier.dom_id(meeting)}_summary_section")
        expect(page).to have_text(meeting.title)
        expect(page).to have_no_css('.layout.hide-content')
        capture(locale, :meeting, clip_to: 'main.column.content')
      end

      # One ticket with its comments and the hours booked on it.
      it 'takes a ticket with its context' do
        ticket = world.ticket(Lalabase::Demo::Fiction::CHAT[:ticket])
        visit organisation_project_ticket_path(world.organisation, world.project(:deichblick), ticket)
        expect(page).to have_text(Lalabase::Demo::Fiction::COMMENTS.last.fetch(locale))
        capture(locale, :ticket)
      end

      # The tickets as a board: a setting per person and project, stored the way the
      # view switch stores it. The board alone, its first three columns: all four come
      # out too small to read at the width of the README.
      it 'takes the ticket board' do
        ViewConfiguration.for_user_project(world.signed_in, world.project(:deichblick), 'tickets')
                         .update!(view_mode: 'kanban')
        visit organisation_project_tickets_path(world.organisation, world.project(:deichblick))
        expect(page).to have_css('.kanban-board')
        expect(page).to have_text(Lalabase::Demo::Fiction::TICKETS[3].fetch(locale))
        columns = [1, 3].map { ".kanban-board > :nth-child(#{_1} of .kanban-column)" }
        capture(locale, :board, clip_to: columns, until_bottom_of: '.kanban-board')
      end

      # The assistant beside the object it was asked about, with the object as its
      # reference: the ticket of the detail motif, and the weekly call. In the README
      # window, from the panel to the right edge: the open panel reaches the bottom, and
      # the sidebar says nothing about the answer.
      it 'takes the assistant beside the ticket' do
        page.driver.browser.manage.window.resize_to(MarketingScreenshots::README_WIDTH, MarketingScreenshots::HEIGHT)
        ticket = world.ticket(Lalabase::Demo::Fiction::TICKET_QUESTION[:ticket])
        visit organisation_project_ticket_path(world.organisation, ticket.project, ticket,
                                               assistant_chat_id: world.ticket_question.id)
        # Three citations, two rows: the comment is listed under its ticket.
        open_citations(2)
        capture(locale, :ticket_assistant, until_bottom_of: 'body', from_left_of: MarketingScreenshots::PANEL)
      end

      it 'takes the assistant beside the meeting' do
        page.driver.browser.manage.window.resize_to(MarketingScreenshots::README_WIDTH, MarketingScreenshots::HEIGHT)
        meeting = world.meetings.fetch(Lalabase::Demo::Fiction::MEETING_QUESTION[:meeting])
        visit organisation_project_meeting_path(world.organisation, meeting.project, meeting,
                                                assistant_chat_id: world.meeting_question.id)
        open_citations(2)
        capture(locale, :meeting_assistant, until_bottom_of: 'body', from_left_of: MarketingScreenshots::PANEL)
      end

      it 'takes the assistant answer with its sources' do
        # Narrower than the other pictures: in full mode the answer runs across the
        # whole window, and at 1600 px the picture came out four times as wide as tall.
        page.driver.browser.manage.window.resize_to(1200, MarketingScreenshots::HEIGHT)
        visit organisation_root_path(organisation_id: world.organisation.id,
                                     assistant_chat_id: world.chat.id, assistant: 'full')
        find('#assistant_panel [data-testid="citation-list"] summary').click
        expect(page).to have_css('#assistant_panel [data-testid="citation-row"]', count: 3)
        # The conversation only: the answer is what the row on the website is about.
        # No margin: around it are the borders of the neighbouring columns.
        capture(locale, :assistant, clip_to: '#assistant_panel_body', margin: 0,
                                    until_bottom_of: '#assistant_panel [data-testid="citation-list"]')
      end

      # The pictures of the website's updates pages: where a change of a release lives.
      # The whole window with its sidebar unless a region says more, all named update_*
      # so the website's import can take them alone.
      context 'for the updates pages' do
        before { use_update_window }

        it 'takes all meetings' do
          visit organisation_meetings_path(world.organisation)
          expect(page).to have_text(world.meetings.last.title)
          capture(locale, :update_all_meetings)
        end

        it 'takes the preferences on one page' do
          visit edit_user_preferences_path
          expect(page).to have_css('main')
          capture(locale, :update_preferences)
        end

        it 'takes the account with its tabs' do
          visit edit_user_registration_path
          expect(page).to have_field('user[email]')
          capture(locale, :update_account)
        end

        it 'takes the people directory' do
          sign_in_as_owner
          visit organisation_people_path(world.organisation)
          expect(page).to have_text(Lalabase::Demo::Fiction.full_name(Lalabase::Demo::Fiction::SIGNED_IN))
          capture(locale, :update_people)
        end

        it 'takes the management area with its sidebar' do
          sign_in_as_owner
          visit organisation_settings_path(world.organisation)
          expect(page).to have_css('nav, aside')
          capture(locale, :update_management)
        end

        # The notifications the fanout would write in the background: the world only
        # leaves the outbox events, and no job runs here.
        def deliver_notifications
          ActsAsTenant.without_tenant do
            OutboxEvent.find_each { |event| ActsAsTenant.with_tenant(event.organisation) { event.process! } }
          end
        end

        it 'takes the glossary' do
          visit organisation_glossary_terms_path(world.organisation)
          expect(page).to have_text(Lalabase::Demo::Fiction::GLOSSARY.fetch(locale).first.first)
          capture(locale, :update_glossary)
        end

        it 'takes the inbox above all organisations' do
          deliver_notifications
          visit all_inboxes_path
          expect(page).to have_text(Lalabase::Demo::Fiction::PARTNER[:tickets].first.fetch(locale))
          capture(locale, :update_all_inboxes)
        end

        it 'takes the inbox with a notification open' do
          deliver_notifications
          notification = ActsAsTenant.with_tenant(world.organisation) do
            Notification.where(recipient_id: world.signed_in.id, channel: 'in_app').order(:created_at).last
          end
          visit organisation_notifications_path(world.organisation, notification: notification.id)
          expect(page).to have_no_css('.layout.hide-content')
          capture(locale, :update_inbox)
        end

        it 'takes a sub-task with its trail' do
          grandchild = world.subtasks.last
          visit organisation_project_tickets_path(world.organisation, grandchild.project, ticket_id: grandchild.id)
          expect(page).to have_text(Lalabase::Demo::Fiction::SUBTASKS[:chain].last.fetch(locale))
          capture(locale, :update_subtasks)
        end

        it 'takes the meeting beside its ticket' do
          link = Lalabase::Demo::Fiction::MEETING_TICKET_LINK
          ticket = world.ticket(link[:ticket])
          meeting = world.meetings.fetch(link[:meeting])
          visit organisation_project_tickets_path(world.organisation, ticket.project, ticket_id: ticket.id)
          within("#meeting-references-#{ticket.id}") { click_link meeting.title }
          expect(page).to have_css('aside.column.panel h2', text: meeting.title)
          capture(locale, :update_meeting_beside_ticket)
        end

        # The conversations of the fiction, through the writers the pages call: the first
        # message starts one, every other is a reply. The signed-in person has read up to
        # the newest message where she wrote herself.
        def start_conversations(locale)
          Lalabase::Demo::Fiction::CONVERSATIONS.map do |spec|
            first, *replies = spec[:posts]
            author = world.person(first[:person])
            recipients = (spec[:people] - [first[:person]]).map { world.person(_1).id }
            params = { title: spec[:title].fetch(locale), body: first.fetch(locale), recipient_ids: recipients }
            conversation = at(MarketingScreenshots::NOW - first[:minutes_ago].minutes) do
              succeed(Actors::StartConversation.call(organisation: world.organisation, params:, current_user: author))
            end
            reply_to(conversation, replies, locale)
            conversation
          end
        end

        def reply_to(conversation, replies, locale)
          newest = replies.map do |post|
            at(MarketingScreenshots::NOW - post[:minutes_ago].minutes) do
              succeed(Actors::PostToConversation.call(conversation:, params: { body: post.fetch(locale) },
                                                      current_user: world.person(post[:person])))
            end
          end.last
          return unless newest && replies.any? { _1[:person] == Lalabase::Demo::Fiction::SIGNED_IN }

          succeed(Actors::MarkConversationRead.call(conversation:, current_user: world.signed_in, up_to: newest.id))
        end

        # The list of the conversations with one of them open in the lane beside it. The
        # switch of this organisation alone, as the operator sets it in the admin area.
        it 'takes the messages' do
          world.organisation.update!(conversations_enabled: true)
          open = start_conversations(locale).first
          visit organisation_conversations_path(world.organisation, conversation: open.id)
          expect(page).to have_css('#ticket_pane [data-lane-title]', text: open.title)
          expect(page).to have_text(Lalabase::Demo::Fiction::CONVERSATIONS.first[:posts].last.fetch(locale))
          capture(locale, :update_messages)
        end

        # As Organisations::InvitationsController#create writes them, without the mail.
        def invite(locale)
          team = world.organisation.roles.find_by!(title: Lalabase::Demo::Fiction::TEAM_ROLE[:title].fetch(locale))
          Lalabase::Demo::Fiction::INVITATIONS.each do |entry|
            world.organisation.invitations.create!(email: entry[:email], locale: entry[:locale].to_s, role: team,
                                                   inviter: world.person(Lalabase::Demo::Fiction::OWNER),
                                                   sent_at: MarketingScreenshots::NOW - entry[:days_ago].days)
          end
        end

        # The members of the organisation and, under them, the invitations still pending,
        # each with its role and its language to change. The form that sends one is a
        # page of its own. The page is longer than the window: scrolled until the
        # invitations end at the bottom of the picture, which leaves the table whole and
        # the line above it out. The assistant is off here, because its capsule hovers
        # over the end of the page, where the invitations are.
        it 'takes the members with their pending invitations' do
          world.organisation.update!(assistant_enabled: false)
          sign_in_as_owner
          invite(locale)
          visit organisation_memberships_path(world.organisation)
          expect(page).to have_css('#pending-invitations li', count: Lalabase::Demo::Fiction::INVITATIONS.size)
          expect(page).to have_no_css(MarketingScreenshots::CAPSULE)
          page.execute_script(<<~JS)
            window.scrollBy(0, document.getElementById('pending-invitations').getBoundingClientRect().bottom +
                               #{MarketingScreenshots::CLIP_MARGIN} - window.innerHeight)
          JS
          expect(box('.members-toolbar')['bottom']).to be <= 0
          expect(box('.members-table')['top']).to be >= 0
          expect(box('#pending-invitations')['bottom'])
            .to be <= page.evaluate_script('window.innerHeight') - MarketingScreenshots::CLIP_MARGIN
          # The whole window: without the capsule nothing hovers over its bottom.
          save_picture(locale, :update_invitations) { |width, height| [0, 0, width, height] }
        end

        # The tickets of the signed-in person with their due dates, through the writer of
        # the ticket form.
        def add_due_tickets(locale)
          Lalabase::Demo::Fiction::DUE_TICKETS.each do |entry|
            due = entry[:due_in] && (MarketingScreenshots::NOW.to_date + entry[:due_in]).iso8601
            attributes = { 'status' => entry[:status], 'priority' => entry[:priority], 'due_date' => due }.compact
            params = { title: entry.fetch(locale), custom_attributes: attributes, assignee_ids: [world.signed_in.id] }
            succeed(Actors::SaveTicket.call(project: world.project(entry[:project]), params:,
                                            current_user: world.signed_in))
          end
        end

        # The overview nobody arranged (the system default layout), led by what is due.
        it 'takes the overview' do
          add_due_tickets(locale)
          visit organisation_root_path(organisation_id: world.organisation.id)
          expect(page).to have_text(Lalabase::Demo::Fiction::DUE_TICKETS.last.fetch(locale))
          # Down to just above the second row of widgets, whose headings would stand there
          # without their content. A few pixels above it: a project name of the sidebar
          # ends there.
          save_picture(locale, :update_overview) do |width, _height|
            second_row = page.evaluate_script(<<~JS)
              document.querySelector('main .grid.grid-rows-1').parentElement.nextElementSibling.getBoundingClientRect().top
            JS
            [0, 0, width, second_row - 4]
          end
        end

        it 'takes the sign-in page' do
          sign_out world.signed_in
          visit new_user_session_path(locale:)
          expect(page).to have_field('user[email]')
          # The drawn window names the host of the request, here the test server's
          # address. The fiction's own stands in for it.
          page.execute_script(<<~JS)
            document.querySelector('.lp-auth-win-url').textContent = '#{Lalabase::Demo::Fiction::DOMAIN}/inbox'
          JS
          capture(locale, :update_sign_in, until_bottom_of: 'body')
        end
      end

      # The pictures of the user help (the documentation repository), named help_*. The help
      # also shows three of the updates pages above: update_inbox, update_all_inboxes and
      # update_management. Its pictures are converted by hand into public/docs/images/ of
      # the help repository.
      context 'for the help pages' do
        before { use_update_window }

        # Ticket #1 open beside the list, its history ending with a comment of the
        # signed-in person that names ticket #2 by its address, as pasted from the browser.
        it 'takes a link to another ticket as a chip' do
          spec = Lalabase::Demo::Fiction::LINKED_TICKETS
          ticket = world.ticket(spec[:ticket])
          target = world.ticket(spec[:target])
          address = page.server.base_url + organisation_project_ticket_path(world.organisation, target.project, target)
          content = "<p>#{spec[:text].fetch(locale)} <a href=\"#{address}\">#{address}</a></p>"
          at(MarketingScreenshots::NOW - 1.hour) do
            succeed(Actors::SavePost.call(ticket:, params: { content: }, current_user: world.signed_in))
          end
          visit organisation_project_tickets_path(world.organisation, ticket.project, ticket_id: ticket.id)
          comment = find('#ticket_display_frame .lexxy-content', text: spec[:text].fetch(locale))
          # The chip cuts a long title; its tooltip carries the whole one.
          chip = comment.find(%(a.object-chip--ticket[href="#{address}"]), text: "##{target.number} ")
          expect(chip[:title]).to eq(target.display_title)
          expect(page).to have_no_css('.layout.hide-content')
          capture(locale, :help_link_chip)
        end

        # The heard form of a term as the correction in the transcript of a meeting
        # leaves it: the transcript first holds the misheard words in the person's line,
        # then the dialog's write replaces them there and learns the form.
        def correct_heard_form(locale)
          spec = Lalabase::Demo::Fiction::HEARD_FORM
          term = Lalabase::Demo::Fiction::GLOSSARY.fetch(locale).fetch(spec[:term]).first
          heard = spec[:heard].fetch(locale)
          meeting = world.meetings.fetch(spec[:meeting])
          speaker = meeting.meeting_participants.find_by!(user_id: world.person(spec[:person]).id)
          lines = meeting.transcript.split("\n", -1)
          line_index = lines.index { _1.start_with?("#{speaker.display_name}:") && _1.include?(term) }
          lines[line_index] = lines[line_index].sub(term, heard)
          meeting = succeed(Actors::SaveMeeting.call(project: meeting.project, params: { transcript: lines.join("\n") },
                                                     id: meeting.id, current_user: world.signed_in))
          place = { line_index:, char_offset: lines[line_index].index(heard), length: heard.length }
          result = Actors::CorrectMeetingTerm.call(
            meeting:, project: meeting.project, heard:, correct: term, scope: 'here', place:,
            digest: Digest::SHA256.hexdigest(meeting.transcript), speaker_id: speaker.id, to_glossary: true,
            current_user: world.signed_in
          )
          succeed(result)
          GlossaryTerm.find_by!(organisation: world.organisation, term:)
        end

        # The glossary with a term open beside it, showing the form the speech recognition
        # heard for it, who said it, in which meeting, and how often.
        it 'takes a term of the glossary with its heard form' do
          term = correct_heard_form(locale)
          meeting = world.meetings.fetch(Lalabase::Demo::Fiction::HEARD_FORM[:meeting])
          visit organisation_glossary_terms_path(world.organisation, term_id: term.id)
          expect(page).to have_css('#glossary_term_display_frame .people-identity__name', text: term.term)
          within('.glossary-heard') do
            expect(page).to have_css('.glossary-heard__form', text: Lalabase::Demo::Fiction::HEARD_FORM[:heard].fetch(locale))
            expect(page).to have_css('.glossary-heard__count',
                                     text: I18n.t('views.organisations.glossary.show.times', count: 1, locale:))
            expect(page).to have_css('.glossary-heard__row', count: 1)
            expect(page).to have_text(Lalabase::Demo::Fiction.full_name(Lalabase::Demo::Fiction::HEARD_FORM[:person]))
            expect(page).to have_link(meeting.title)
          end
          capture(locale, :help_glossary_term)
        end

        # The import of a pasted list, checked and not yet imported: through the "···" of
        # the head, the textarea and its button, as a person does it.
        it 'takes the check of a list for the glossary' do
          lines = Lalabase::Demo::Fiction::GLOSSARY_IMPORT.fetch(locale)
          visit organisation_glossary_terms_path(world.organisation)
          find('.people-head [data-controller~="dropdown"] button').click
          find('[data-glossary-import-link]').click
          fill_in 'glossary_import_text', with: lines.join("\n")
          click_button I18n.t('views.organisations.glossary.import.check', locale:)
          expect(page).to have_css('[data-glossary-import-preview] [data-glossary-import-line]', count: lines.size)
          expect(page).to have_css('[data-glossary-import-count="new"]',
                                   text: I18n.t('views.organisations.glossary.import.counts.new', count: 3, locale:))
          expect(page).to have_css('[data-glossary-import-count="existing"]',
                                   text: I18n.t('views.organisations.glossary.import.counts.existing', count: 1, locale:))
          capture(locale, :help_glossary_import)
        end

        # The setting the meetings guide explains: the project that takes meetings a
        # program sends without one, chosen. The management picture of the updates page
        # shows the same page without a choice.
        it 'takes the inbox project of the organisation' do
          sign_in_as_owner
          inbox = world.project(:deichblick)
          world.organisation.update!(meeting_inbox_project: inbox)
          visit organisation_settings_path(world.organisation)
          expect(page).to have_select('organisation[meeting_inbox_project_id]', selected: inbox.name)
          capture(locale, :help_meeting_inbox)
        end
      end

      # The motifs of the website's rows once more, for a phone and in the app's phone
      # layout. One detail each, across the whole screen, from one seam of the layout to
      # another.
      context 'on a phone' do
        before do
          driven_by :marketing_phone_chrome
          set_browser_clock
        end

        # The project's tabs, the saved filters and the first four tickets with status.
        it 'takes the ticket list for phones' do
          visit organisation_project_tickets_path(world.organisation, world.project(:deichblick), viewport: 'mobile')
          expect(page).to have_css('.mobile-tickets > .mobile-ticket-row', minimum: 4)
          capture_phone(locale, :tickets_phone, from: '.mobile-project-tabs',
                                                to: '.mobile-tickets > .mobile-ticket-row:nth-child(4)')
        end

        # The week's bookings per ticket with their durations, from the filter down to the
        # last one. The page's own title would repeat the bar above it.
        it 'takes the time list for phones' do
          visit organisation_time_sessions_path(world.organisation, date_range: 'this_week')
          expect(page).to have_text(Lalabase::Demo::Fiction::TICKETS[3].fetch(locale))
          capture_phone(locale, :time_phone, from: '#timeSessions [data-controller~="mobile-filter-drawer"]',
                                             to: '#timeSessions .md\\:hidden .space-y-6', above: 12)
        end

        # The note the assistant cites, whole, under the project's tabs.
        it 'takes the open note for phones' do
          visit organisation_project_knowledge_index_path(world.organisation, world.project(:deichblick),
                                                          note_id: world.notes.first.id, viewport: 'mobile')
          expect(page).to have_css('.note-content')
          capture_phone(locale, :knowledge_phone, from: '.mobile-project-tabs', to: '.note-content')
        end

        # The weekly call from its title down to the end of the AI summary.
        it 'takes the meeting for phones' do
          meeting = world.meetings.fetch(Lalabase::Demo::Fiction::MEETING_QUESTION[:meeting])
          visit organisation_project_meeting_path(world.organisation, meeting.project, meeting, viewport: 'mobile')
          summary = "##{ActionView::RecordIdentifier.dom_id(meeting)}_summary_section"
          expect(page).to have_css(summary)
          capture_phone(locale, :meeting_phone, from: '#meeting-header > h2', to: summary, above: 16)
        end

        # The open assistant: question, answer and its three sources.
        it 'takes the assistant answer for phones' do
          visit organisation_root_path(organisation_id: world.organisation.id,
                                       assistant_chat_id: world.chat.id, assistant: 'full')
          open_citations(3)
          capture_phone(locale, :assistant_phone, from: MarketingScreenshots::PANEL,
                                                  to: '#assistant_panel [data-testid="citation-list"]')
        end

        # The assistant on the ticket it was asked about, as in the README picture. On a
        # phone it covers the ticket.
        it 'takes the assistant on the ticket for phones' do
          ticket = world.ticket(Lalabase::Demo::Fiction::TICKET_QUESTION[:ticket])
          visit organisation_project_ticket_path(world.organisation, ticket.project, ticket,
                                                 assistant_chat_id: world.ticket_question.id, viewport: 'mobile')
          open_citations(2)
          capture_phone(locale, :ticket_assistant_phone, from: MarketingScreenshots::PANEL,
                                                         to: '#assistant_panel [data-testid="citation-list"]')
        end
      end
    end
  end
end
