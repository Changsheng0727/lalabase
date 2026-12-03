# frozen_string_literal: true

require 'rails_helper'

# What:  the words a person reads for two places: the list of what happened ("Mitteilungen",
#        in English "Notifications") and the place where people write to each other
#        ("Nachrichten", "Messages"). Pinned where they are read: the sidebar inside an
#        organisation, the sidebar above the organisations, the head of the notifications
#        page, its settings page and the phone's "Mehr" page, in German and in English.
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
  # ("wird benachrichtigt"), and English keeps "conversation" for one thread.
  old_words_read = { 'de' => nil, 'en' => /inbox/i }.freeze

  words = {
    'de' => { list: 'Mitteilungen', all: 'Alle Mitteilungen', messages: 'Nachrichten', settings: 'Einstellungen',
              meetings: 'Meetings' },
    'en' => { list: 'Notifications', all: 'All notifications', messages: 'Messages', settings: 'Settings',
              meetings: 'Meetings' }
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

  # The label of a link without its count.
  def label(link)
    link.text.squish.sub(/\A\d+ /, '').sub(/ ?\d+\z/, '')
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

  def sidebar_row(doc, path)
    doc.at_css("a.sidebar-row[href='#{path}']").tap { |row| expect(row).to be_present, "no sidebar row to #{path}" }
  end

  words.each do |locale, word|
    describe "in #{locale}" do
      it 'names the rows of the sidebar inside an organisation' do
        doc = page_at(organisation_people_path(organisation), locale)

        expect(label(sidebar_row(doc, organisation_notifications_path(organisation)))).to eq(word[:list])
        expect(label(sidebar_row(doc, organisation_conversations_path(organisation)))).to eq(word[:messages])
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
        expect(doc.at_css('[data-section-crumb]').text.squish.delete('‹').squish)
          .to eq("#{word[:list]} / #{word[:settings]}")
        expect(doc.at_css('title').text.squish).to start_with(word[:settings])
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

      it 'names the messages page' do
        doc = page_at(organisation_conversations_path(organisation), locale)

        expect(doc.at_css('main h1').text.squish).to eq(word[:messages])
        expect(old_words_found(old_words.fetch(locale), old_words_read.fetch(locale))).to be_empty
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
