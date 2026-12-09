# frozen_string_literal: true

require 'rails_helper'

# What:  the words a person reads for two places: the list of what happened ("Mitteilungen",
#        in English "Notifications") and the place where people write to each other
#        ("Nachrichten", "Messages"). Pinned where they are read: the sidebar inside an
#        organisation, the sidebar above the organisations, the head of the notifications
#        page, its settings and statistics pages, the way of an archived row back, the
#        messages page and the phone's "Mehr" page, in German and in English. And the door
#        behind the link of a mail: what it switches off, and what it says it did. And the
#        two places that say who a ticket tells: its history and the dialog that moves it.
# Why:   the list was "Inbox" in the navigation, "Benachrichtigungen" on its settings page
#        and "Gesamt-Inbox" above the organisations, and the messages were "Konversationen":
#        one thing under three names, and "Inbox" promised a mailbox right next to the place
#        that holds the messages.
# How:   every example first proves its page (status 200, the new word in its place) and only
#        then says that the old words are gone from the whole answer, markup included.
RSpec.describe 'The words for notifications and messages', :ci_guard, :conversations_on, type: :request do
  # Read in the whole answer: text, attributes and comments. A name in the markup is written
  # small (the address /inbox, a controller "all-inboxes-live"), a word for a person is not.
  old_words = {
    'de' => /Inbox|Benachrichtig|Konversation|Meldung|Gesamt-/,
    'en' => /Inbox|All inboxes/
  }.freeze

  # Read in what a person reads or hears, in any case. English only: German keeps the verb
  # ("wird benachrichtigt"), and English keeps "conversation" for one thread. The German
  # words for the two places count as old on an English page: a value that is missing in
  # English falls back to the German one without a sound.
  old_words_read = { 'de' => nil, 'en' => /inbox|Mitteilung|Nachricht|Unterhaltung|Einstellung/i }.freeze

  words = {
    'de' => { list: 'Mitteilungen', all: 'Alle Mitteilungen', messages: 'Nachrichten', settings: 'Einstellungen',
              meetings: 'Meetings', statistics: 'Statistik', no_messages: 'Noch keine Nachrichten',
              thread: 'Unterhaltung', by_mail: 'per Mail' },
    'en' => { list: 'Notifications', all: 'All notifications', messages: 'Messages', settings: 'Settings',
              meetings: 'Meetings', statistics: 'Statistics', no_messages: 'No messages yet',
              thread: 'Conversation', by_mail: 'mails' }
  }.freeze

  let(:user) { create(:user) }
  let(:organisation) { create(:organisation, name: 'Nordwind GmbH') }
  let(:second_organisation) { create(:organisation, name: 'Suedhang AG') }

  def join(org)
    ActsAsTenant.with_tenant(org) do
      create(:membership, user: user, organisation: org, role: create(:admin_role, organisation: org), active: true)
      create(:project, organisation: org)
    end
  end

  before do
    join(organisation)
    sign_in user
    Prosopite.pause # these examples read words, not queries
  end

  after { ActsAsTenant.current_tenant = nil }

  def page_at(path, locale, **params)
    get path, params: params.merge(locale: locale)
    expect(response).to have_http_status(:ok), "#{response.status} #{response.location}"
    Nokogiri::HTML(response.body)
  end

  # The label of a link as the eye reads it, without its count. Words that stand in the
  # link for a screen reader alone (.sr-only: what a number counts) are left out here and
  # asked by #spoken.
  def label(link)
    seen = link.dup
    seen.css('.sr-only').each(&:remove)
    seen.text.squish.sub(/\A\d+ /, '').sub(/ ?\d+\z/, '')
  end

  # The same link as a screen reader says it: without what is hidden from it.
  def spoken(link)
    heard = link.dup
    heard.css('[aria-hidden="true"]').each(&:remove)
    heard.text.squish
  end

  # What a person reads or hears of the answer: its text and the attributes that carry words.
  def read_by_a_person
    doc = Nokogiri::HTML(response.body)
    doc.css('script, style, template').remove
    [doc.text, *doc.xpath('//@title | //@aria-label | //@placeholder | //@alt').map(&:value)].join("\n")
  end

  # Every old word in the answer, with what stands around it.
  def old_words_found(in_markup, in_reading)
    found = response.body.scan(/.{0,50}(?:#{in_markup.source}).{0,50}/)
    found += read_by_a_person.scan(/.{0,50}#{in_reading.source}.{0,50}/i) if in_reading
    found
  end

  def crumb_line(doc)
    doc.at_css('[data-section-crumb]').text.squish.delete('‹').squish
  end

  def sidebar_row(doc, path)
    doc.at_css("a.sidebar-row[href='#{path}']").tap { |row| expect(row).to be_present, "no sidebar row to #{path}" }
  end

  words.each do |locale, word|
    describe "in #{locale}" do
      it 'names the rows of the sidebar inside an organisation' do
        doc = page_at(organisation_people_path(organisation), locale)

        expect(label(sidebar_row(doc, organisation_notifications_path(organisation)))).to eq(word[:list])
        expect(label(sidebar_row(doc, organisation_conversations_path(organisation)))).to eq(word[:messages])
        # The row of the messages shows its name to the eye and says its words to a screen
        # reader; with nothing unread both are the name of the place, once each.
        expect(spoken(sidebar_row(doc, organisation_conversations_path(organisation)))).to eq(word[:messages])
        expect(label(sidebar_row(doc, organisation_meetings_path(organisation)))).to eq(word[:meetings])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      it 'names the head of the notifications page' do
        doc = page_at(organisation_notifications_path(organisation), locale, state_filters: %w[read unread])

        expect(doc.at_css('title').text.squish).to start_with(word[:list])
        expect(doc.at_css('main h1').text.squish).to eq(word[:list])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      it 'names the section in the head of the settings page and the page in its crumb line' do
        doc = page_at(preferences_organisation_notifications_path(organisation), locale)

        expect(doc.at_css('main h1').text.squish).to eq(word[:list])
        expect(crumb_line(doc)).to eq("#{word[:list]} / #{word[:settings]}")
        expect(doc.at_css('title').text.squish).to start_with(word[:settings])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      it 'names the section in the head of the statistics page and the page in its crumb line' do
        doc = page_at(stats_organisation_notifications_path(organisation), locale)

        expect(doc.at_css('main h1').text.squish).to eq(word[:list])
        expect(crumb_line(doc)).to eq("#{word[:list]} / #{word[:statistics]}")
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      # The button on an archived row: it puts the row back among the notifications and
      # names them by their name.
      it 'names the way of an archived row back by the name of the list' do
        ActsAsTenant.with_tenant(organisation) do
          project = Project.find_by!(organisation: organisation)
          ticket = create(:ticket, project: project, organisation: organisation, title: 'Regal wackelt')
          create(:notification, recipient: user, organisation: organisation, project: project, notifiable: ticket,
                                event_type: 'ticket_commented', channel: 'in_app', state: 'archived',
                                read_at: 1.hour.ago, archived_at: 1.hour.ago)
        end
        doc = page_at(organisation_notifications_path(organisation), locale, state_filters: ['archived'])
        back = I18n.t('views.organisations.notifications.actions.unarchive', locale: locale)

        expect(doc.css('main form[action$="/unarchive"] button').map { |button| button.text.squish }).to include(back)
        expect(back).to match(/#{word[:list]}/i)
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      it 'names the rows of the phone\'s "Mehr" page' do
        doc = page_at(organisation_mobile_more_path(organisation), locale, viewport: 'mobile')
        rows = doc.css('main a').to_h { |link| [link['href'], label(link)] }

        expect(rows[organisation_conversations_path(organisation)]).to eq(word[:messages])
        expect(rows[organisation_meetings_path(organisation)]).to eq(word[:meetings])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      it 'names the bottom bar of the phone' do
        doc = page_at(organisation_mobile_more_path(organisation), locale, viewport: 'mobile')
        bar = doc.css('.mobile-bottom-links > a').to_h { |link| [link['href'], label(link)] }

        expect(bar[organisation_notifications_path(organisation)]).to eq(word[:list])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      it 'names the messages page, also while nobody has written' do
        doc = page_at(organisation_conversations_path(organisation), locale)

        expect(doc.at_css('main h1').text.squish).to eq(word[:messages])
        expect(doc.at_css('main').text.squish).to include(word[:no_messages])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      # The handover (2026-12-09): the list of what one would leave short, its empty line,
      # the line and the question on the members page, the notice after a request, and the
      # row of the request in the member's list. Each names the threads by the word of a
      # thread, never by an old one.
      describe 'the handover' do
        let(:member) do
          create(:user).tap do |person|
            ActsAsTenant.with_tenant(organisation) do
              create(:membership, user: person, organisation: organisation,
                                  role: create(:role, organisation: organisation), active: true)
            end
          end
        end
        let(:membership) { ActsAsTenant.with_tenant(organisation) { Membership.find_by!(user: member) } }

        it 'names the handover list and its empty line' do
          doc = page_at(organisation_conversations_path(organisation), locale, handover: 1)

          expect(crumb_line(doc)).to start_with(word[:messages])
          expect(doc.at_css('[data-handover-sentence]')).to be_present
          expect(doc.at_css('[data-handover-empty]')).to be_present
          expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
        end

        it 'names the line and the question on the members page, and the notice after a request' do
          page_at(organisation_memberships_path(organisation), locale, membership_id: membership.id)
          expect(response.body).to include(CGI.escapeHTML(I18n.t('member_management.handover_first', name: member.full_name,
                                                                                                     locale: locale)))
          expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty

          # The language of a request is read from its address (?locale=), never its body.
          post organisation_membership_handover_request_path(organisation, membership, locale: locale)
          notice = flash[:notice]
          expect(notice).to eq(I18n.t('member_management.handover_requested', name: member.full_name, locale: locale))
          expect(notice).not_to match(old_words.fetch(locale))
          expect(notice).not_to match(old_words_read.fetch(locale)) if old_words_read.fetch(locale)
        end

        it 'names the row of a request in the list of the member' do
          ActsAsTenant.with_tenant(organisation) do
            Actors::RequestConversationHandover.call(membership: membership, current_user: user)
          end
          sign_in member
          page_at(organisation_notifications_path(organisation), locale, state_filters: %w[read unread])

          expect(response.body).to include(I18n.t('views.organisations.notifications.handover_request', locale: locale))
          expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
        end
      end

      # One thread is a "Unterhaltung" ("conversation"); the place is "Nachrichten". A
      # thread without a title and without anybody else in it is listed by that word.
      it 'names a thread that has no title and nobody else in it' do
        thread = ActsAsTenant.with_tenant(organisation) do
          create(:conversation, :untitled, organisation: organisation, creator: user).tap do |conversation|
            create(:conversation_participant, conversation: conversation, organisation: organisation, user: user)
          end
        end
        doc = page_at(organisation_conversations_path(organisation), locale)
        # A row opens its conversation in the lane beside the list: the address of the list
        # with the conversation named.
        row = doc.at_css("main a[href='#{organisation_conversations_path(organisation, conversation: thread.id)}']")

        expect(row).to be_present
        expect(row.text.squish).to include(word[:thread])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
      end

      # The link "unsubscribe" of a mail leads here, for somebody without a session. The
      # door switches off the mails of one event and leaves the rows of the list alone,
      # and its answer says exactly that.
      it 'ends the mails of one event behind the link of a mail, and says so' do
        token = JWT.encode({ user_id: user.id, event_type: 'ticket_commented', organisation_id: organisation.id,
                             exp: 1.day.from_now.to_i }, Rails.application.secret_key_base, 'HS256')
        sign_out user

        patch unsubscribe_notifications_path(token: token, locale: locale)

        expect(response).to have_http_status(:found)
        switched = ActsAsTenant.with_tenant(organisation) do
          NotificationPreference.where(user: user, event_type: 'ticket_commented').pluck(:channel, :enabled)
        end
        expect(switched).to eq([['email', false]])
        # How the sentence names the event is the door's own business (it puts in the raw
        # name today) and is not held here. That it names one is: the answer is the
        # sentence of the locale file with a word in every place of its placeholder,
        # wherever in the sentence that stands. A word is three letters in a row here: a
        # blank or punctuation is no name, and every event's name has a word that long.
        sentence = I18n.t('flash.notification_unsubscribes.unsubscribed', locale: locale, event_type: "\n")
        expect(sentence).to include("\n")
        around_the_name = sentence.split("\n", -1).map { |part| Regexp.escape(part) }
        names = flash[:notice].match(/\A#{around_the_name.join('(.+)')}\z/)&.captures
        expect(names).to be_present
        expect(names).to all(match(/\p{L}{3}/))
        expect(flash[:notice]).to include(word[:by_mail])
        expect(flash[:notice]).not_to match(old_words.fetch(locale))
        expect(flash[:notice]).not_to match(old_words_read.fetch(locale)) if old_words_read.fetch(locale)
      end

      # Who a ticket tells is a list of people, and both places that speak of it use the
      # verb: nobody is added to "Mitteilungen" ("Notifications"), which is each person's
      # own list, and nobody has a "subscription" to it.
      describe 'the people a ticket tells' do
        list_words = /Mitteilung|Benachrichtigung|Abonnement|notifications?\b|subscription|Inbox/i
        told = {
          'de' => { added: 'Benachrichtigt: Anna Berg', removed: 'Nicht mehr benachrichtigt: Carla Roth',
                    changed: 'Benachrichtigte geändert: Dora Lang, Emil Voss',
                    move: 'Folgende Personen werden nach dem Verschieben nicht benachrichtigt:' },
          'en' => { added: 'Notified: Anna Berg', removed: 'No longer notified: Carla Roth',
                    changed: 'Notified people changed: Dora Lang, Emil Voss',
                    move: 'The following people will not be notified after the move:' }
        }.freeze
        # A sentence that says somebody is "no longer" told claims they were told before.
        no_longer = /nicht mehr benachrichtigt|no longer (?:be )?notified/i
        # One that gives missing access to the target project as the reason claims they
        # cannot open it. A tripwire for the wordings at hand, not for every way to say it.
        no_access = /kein\w* Zugriff|ohne Zugriff|no access|cannot access|without access/i

        let(:project) { ActsAsTenant.with_tenant(organisation) { Project.find_by!(organisation: organisation) } }
        let(:ticket) do
          ActsAsTenant.with_tenant(organisation) do
            create(:ticket, project: project, organisation: organisation, creator: user, title: 'Regal wackelt')
          end
        end

        def history_step(action, subscriber, at)
          ActsAsTenant.with_tenant(organisation) do
            create(:activity, action: action, key: "ticket.#{action}", trackable: ticket, actor: user,
                              organisation: organisation, secondary: subscriber,
                              parameters: { 'display_name' => ticket.title }).update_column(:created_at, at)
          end
        end

        it 'says in the history of the ticket who is told and who no longer is' do
          history_step('subscriber_added', create(:user, first_name: 'Anna', last_name: 'Berg'), 3.days.ago)
          history_step('subscriber_removed', create(:user, first_name: 'Carla', last_name: 'Roth'), 1.day.ago)

          doc = page_at(timeline_organisation_project_ticket_path(organisation, project, ticket), locale)
          history = doc.text.squish

          expect(history).to include(told.dig(locale, :added)).and include(told.dig(locale, :removed))
          expect(history.scan(/.{0,40}(?:#{list_words.source}).{0,40}/i)).to be_empty
        end

        # Steps one person takes within minutes fold into one line of the history.
        it 'names the people in the one line a run of changes folds into' do
          first_step = 5.days.ago.change(hour: 10, min: 28)
          history_step('subscriber_added', create(:user, first_name: 'Dora', last_name: 'Lang'), first_step)
          history_step('subscriber_added', create(:user, first_name: 'Emil', last_name: 'Voss'), first_step + 2.minutes)

          doc = page_at(timeline_organisation_project_ticket_path(organisation, project, ticket), locale)
          history = doc.text.squish

          expect(history).to include(told.dig(locale, :changed))
          expect(history.scan(/.{0,40}(?:#{list_words.source}).{0,40}/i)).to be_empty
        end

        # Somebody who reads the tickets of the first project and nothing in the second,
        # with a row for this ticket.
        def reader_of_the_first_project(first_name, last_name)
          create(:user, first_name: first_name, last_name: last_name).tap do |person|
            create(:membership, user: person, organisation: organisation, active: true)
            create(:project_permission, user: person, project: project, tickets_access: 'read_only')
          end
        end

        # The dialog lists everybody with a row for the ticket who cannot read the tickets
        # of the target project: somebody who follows it, somebody who muted it and was
        # told nothing before the move either, and somebody who reads another area of the
        # target and can open it. So the sentence says what holds after the move for all
        # three: it claims no change, and it gives no reason that holds for some of them
        # only. Should the list ever leave muted people out, it may say "no longer".
        # The fourth person loses an assignment: the line about assignments stands above
        # with a reason of its own, which this example does not hold, so what the block
        # of the people may not say is asked of that block and not of the whole dialog.
        it 'lists in the move dialog everybody who is not told after the move, and claims nothing more about them' do
          target = ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) }
          lena = ActsAsTenant.with_tenant(organisation) do
            anna = reader_of_the_first_project('Anna', 'Berg')
            NotificationSubscription.subscribe_other(user: anna, item: ticket, subscribed_by: user)
            mia = reader_of_the_first_project('Mia', 'Kurz')
            NotificationSubscription.toggle_for(user: mia, item: ticket, mode: 'mute')
            TicketAssignment.create!(ticket: ticket, user: reader_of_the_first_project('Paul', 'Ast'))
            reader_of_the_first_project('Lena', 'Kern').tap do |person|
              create(:project_permission, user: person, project: target, documents_access: 'read_only')
              NotificationSubscription.subscribe_other(user: person, item: ticket, subscribed_by: user)
            end
          end
          modes, lena_opens_the_target = ActsAsTenant.with_tenant(organisation) do
            [NotificationSubscription.where(subscribable: ticket).joins(:user).pluck('users.first_name', :mode),
             AccessCheck::ProjectAccessService.can_access_project?(lena, target)]
          end
          expect(modes).to include(%w[Anna follow], %w[Mia mute], %w[Lena follow])
          expect(lena_opens_the_target).to be(true)

          doc = page_at(move_preflight_organisation_project_ticket_path(organisation, project, ticket), locale,
                        target_project_id: target.id)
          dialog = doc.text.squish
          lists = doc.css('turbo-frame#move-ticket-impact ul')
          expect(lists.size).to eq(2)
          sentence = doc.css('turbo-frame#move-ticket-impact p').find { |line| line.text.squish == told.dig(locale, :move) }
          expect(sentence).to be_present, "no line of the dialog reads exactly #{told.dig(locale, :move).inspect}: #{dialog}"
          people = sentence.parent.text.squish

          expect(people).to include('Anna Berg').and include('Mia Kurz').and include('Lena Kern')
          expect(people).not_to match(no_access)
          expect(dialog).not_to match(no_longer)
          expect(dialog.scan(/.{0,40}(?:#{list_words.source}).{0,40}/i)).to be_empty
        end
      end

      # The pages above the organisations read rows across tenants in one snapshot, so
      # these examples commit what they set up.
      describe 'above the organisations', :real_transactions do
        before { join(second_organisation) }

        def level_rows(doc)
          nav = doc.at_css('[data-all-inboxes-nav]')
          expect(nav).to be_present
          nav.css('a').map { |link| label(link) }
        end

        it 'names the row of the sidebar on the overview and on the list itself' do
          [select_organisation_path, all_inboxes_path].each do |path|
            expect(level_rows(page_at(path, locale))).to include(word[:all])
            expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
          end
        end

        it 'names the head of the list of all organisations' do
          doc = page_at(all_inboxes_path, locale)

          expect(doc.at_css('title').text.squish).to start_with(word[:all])
          expect(doc.at_css('main h1').text.squish).to eq(word[:all])
          expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
        end

        it 'names the globe beside the sidebar row and the row of the "Mehr" page' do
          doc = page_at(organisation_people_path(organisation), locale)
          globe = doc.at_css("a[data-sidebar-across][href='#{all_inboxes_path}']")
          expect(globe['aria-label']).to eq(I18n.t('navigation.across_organisations.inbox', locale: locale))
          expect(globe['aria-label']).to start_with(word[:list])

          more = page_at(organisation_mobile_more_path(organisation), locale, viewport: 'mobile')
          expect(more.css('main a').map { |link| label(link) }).to include(word[:all])
          expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
        end
      end
    end
  end
end
