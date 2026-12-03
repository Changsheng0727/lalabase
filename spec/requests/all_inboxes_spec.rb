# frozen_string_literal: true

require 'rails_helper'

# What: the inbox above the organisations ("Alle Mitteilungen", GET /inbox). One list
#       over every organisation a person is an active member of: each row names
#       its organisation and leaves for that organisation's inbox with the row
#       open. The rows are the ones the organisation's own inbox shows (the one
#       inbox rule, per organisation), and looking at the page never moves the
#       organisation the session works in.
# Why:  a person with one organisation per customer had to visit every inbox in
#       turn. The page reads across tenants, so everything it must NOT show is
#       pinned here: another person's rows, a lost project, a left organisation.
RSpec.describe 'Inbox above the organisations', :ci_guard, :real_transactions, type: :request do
  let(:user) { create(:user) }
  let(:north) { create(:organisation, name: 'Nordwind GmbH') }
  let(:south) { create(:organisation, name: 'Suedhang AG') }

  def project_in(org, **attributes)
    ActsAsTenant.with_tenant(org) { create(:project, organisation: org, **attributes) }
  end

  # last_event_at: the row's latest event, which moves when a later event folds into
  # the row; created_at does not. The factory lets both follow created_at.
  def ticket_row(org, project, title, recipient: user, state: :delivered, created_at: Time.current,
                 last_event_at: created_at)
    ActsAsTenant.with_tenant(org) do
      ticket = create(:ticket, project: project, title: title)
      create(:notification, recipient: recipient, organisation: org, project: project, notifiable: ticket,
                            event_type: 'ticket_commented', channel: 'in_app', state: state, created_at: created_at,
                            first_event_at: created_at, last_event_at: last_event_at,
                            read_at: %i[read archived].include?(state) ? 1.hour.ago : nil,
                            archived_at: state == :archived ? 1.hour.ago : nil)
    end
  end

  let(:north_project) { project_in(north, name: 'Lager') }
  let(:south_project) { project_in(south, name: 'Versand') }

  # The fixtures repeat lookups per organisation (memberships, rights); the
  # requests below are what Prosopite watches.
  let!(:north_row) do
    Prosopite.pause do
      make_token_owner_a_member(user, north, projects: [north_project])
      ticket_row(north, north_project, 'Regal wackelt', created_at: 2.hours.ago)
    end
  end
  let!(:south_row) do
    Prosopite.pause do
      make_token_owner_a_member(user, south, projects: [south_project])
      ticket_row(south, south_project, 'Paket fehlt', created_at: 1.hour.ago)
    end
  end

  before { sign_in user }

  after { ActsAsTenant.current_tenant = nil }

  def page(**params)
    get all_inboxes_path(**params)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def row_of(doc, notification)
    doc.at_css(%(.inbox-row[data-notification-id="#{notification.id}"]))
  end

  def listed_ids(doc)
    doc.css('.inbox-row').pluck('data-notification-id')
  end

  describe 'the list' do
    it 'shows the rows of every organisation in one list, newest first' do
      expect(listed_ids(page)).to eq([south_row.id, north_row.id])
    end

    # The order of the token inbox: a row created days ago whose latest event came a
    # moment ago is the most recent row, in both views of the page.
    it 'puts the row with the latest event first, also when it was created first' do
      old_but_active = Prosopite.pause do
        ticket_row(north, north_project, 'Lange offen', created_at: 3.days.ago, last_event_at: 5.minutes.ago)
      end

      expect(listed_ids(page)).to eq([old_but_active.id, south_row.id, north_row.id])
      expect(listed_ids(page(view_mode: 'chronological'))).to eq([old_but_active.id, south_row.id, north_row.id])
    end

    it 'names the organisation on every row' do
      doc = page
      expect(row_of(doc, north_row).at_css('.inbox-row__meta-text').text).to start_with('Nordwind GmbH · ')
      expect(row_of(doc, south_row).at_css('.inbox-row__meta-text').text).to start_with('Suedhang AG · ')
    end

    # S3: a ticket row opens in the lane of this page (all_inboxes_lane_spec.rb), as a row
    # does inside an organisation; nothing on it leads into the organisation's inbox.
    it 'opens a ticket row in the lane of this page, with the row named in the address' do
      link = row_of(page, south_row).at_css('a.inbox-row__link')
      expect(URI(link['href']).path).to eq(all_inboxes_path)
      expect(Rack::Utils.parse_nested_query(URI(link['href']).query)).to include('notification' => south_row.id)
      expect(link['data-turbo-frame']).to eq('ticket_pane')
      expect(link['data-inbox-master-item-lane-value']).to be_nil
    end

    # S4: a row about an event of a project opens in the lane of this page as well
    # (Inbox::LaneKind; the lane itself: all_inboxes_lane_spec.rb). One event with a title
    # titles the row, a bundle keeps the name of the project.
    describe 'a row about an event of a project' do
      let(:colleague) { create(:user, first_name: 'Kai', last_name: 'Kollege') }

      def note_event(project, title, **options)
        Prosopite.pause do
          project_event_row(south, project, 'note_created', recipient: user, actor: colleague,
                                                            parameters: { 'note_title' => title }, activity: false, **options)
        end
      end

      before do
        ActsAsTenant.with_tenant(south) do
          ProjectPermission.find_by!(user: user, project: south_project).update!(notes_access: 'read_write', members_access: 'read_only')
        end
      end

      it 'opens in the lane of this page and shows the title of the note' do
        note_row = note_event(south_project, 'Protokoll Versand')

        row = row_of(page, note_row)
        link = row.at_css('a.inbox-row__link')
        expect(URI(link['href']).path).to eq(all_inboxes_path)
        expect(Rack::Utils.parse_nested_query(URI(link['href']).query)).to include('notification' => note_row.id)
        expect(link['data-turbo-frame']).to eq('ticket_pane')
        expect(link['data-controller']).to eq('inbox-master-item')
        expect(row.at_css('.inbox-row__title').text).to eq('Protokoll Versand')
      end

      it 'titles a bundle of two events with the project, and each of them alone with its own title' do
        newest = note_event(south_project, 'Protokoll Versand', created_at: 10.minutes.ago)
        older = Prosopite.pause do
          project_event_row(south, south_project, 'member_added', recipient: user, actor: colleague,
                                                                  parameters: { 'user_name' => 'Mia Neu' }, activity: false,
                                                                  created_at: 20.minutes.ago)
        end

        expect(row_of(page, newest).at_css('.inbox-row__title').text).to eq('Versand')
        chronological = page(view_mode: 'chronological')
        expect(row_of(chronological, newest).at_css('.inbox-row__title').text).to eq('Protokoll Versand')
        expect(row_of(chronological, older).at_css('.inbox-row__title').text).to eq('Versand')
      end

      # What a row needs of its event stands in the payload: the list loads no activity and
      # no object per row (above the organisations such a read would have no tenant).
      it 'reads the same number of statements for ten such rows as for two' do
        statements = lambda do
          capture_sql { get all_inboxes_path(view_mode: 'chronological') }.size
        end
        2.times { |n| note_event(south_project, "Protokoll #{n}", created_at: n.minutes.ago) }
        get all_inboxes_path(view_mode: 'chronological') # warm-up: caches of the first request
        with_two = statements.call
        expect(Nokogiri::HTML(response.body).css('.inbox-row').size).to eq(4)

        8.times { |n| note_event(south_project, "Protokoll #{n + 2}", created_at: (n + 2).minutes.ago) }
        with_ten = statements.call

        expect(Nokogiri::HTML(response.body).css('.inbox-row').size).to eq(12)
        expect(Nokogiri::HTML(response.body).css('.inbox-row__title').map(&:text)).to include('Protokoll 9')
        expect(with_ten).to eq(with_two)
      end
    end

    it 'leaves for its organisation with a row the lane has no kind for (an old row filed under a note)' do
      note_row = Prosopite.pause do
        ActsAsTenant.with_tenant(south) do
          ProjectPermission.find_by!(user: user, project: south_project).update!(notes_access: 'read_write')
          create(:notification, recipient: user, organisation: south, project: south_project,
                                notifiable: create(:note, project: south_project), event_type: 'system_message',
                                channel: 'in_app', state: :delivered)
        end
      end
      link = Prosopite.pause { row_of(page(view_mode: 'chronological'), note_row).at_css('a.inbox-row__link') }
      expect(link['href']).to start_with(organisation_notifications_path(south))
      expect(link['data-turbo-frame']).to eq('_top')
    end

    # The bulk bar of the organisation's inbox, on the routes of this page
    # (the write: all_inboxes_bulk_actions_spec).
    describe 'the bulk bar' do
      it 'gives every row its checkbox, with the organisation the question names' do
        doc = page
        box = row_of(doc, south_row).at_css('input.inbox-row__check[data-inbox-bulk-select-target="checkbox"]')

        expect(doc.css('.inbox-row').size).to eq(doc.css('.inbox-row__check').size)
        expect(box['data-notification-id']).to eq(south_row.id)
        expect(box['data-organisation-id']).to eq(south.id)
        expect(box['data-organisation-name']).to eq('Suedhang AG')
      end

      it 'stands in the head, under the controller that holds the selection, with the two actions of a selection' do
        doc = page(org: north.id, state_filters: %w[unread])
        column = doc.at_css('.inbox-list-column[data-controller~="inbox-bulk-select"]')
        expect(column['data-inbox-bulk-select-follow-address-value']).to eq('true')
        expect(column.at_css('#inbox_master_list')).to be_present

        forms = column.css('.inbox-bulk form[data-inbox-bulk-select-target="form"]')
        expect(forms.map { |form| URI(form['action']).path }).to eq(%w[/inbox/selection/mark_read /inbox/selection/archive])
        expect(forms.map { |form| form.at_css('input[name="_method"]')['value'] }).to all(eq('patch'))
        forms.each do |form|
          expect(Rack::Utils.parse_nested_query(URI(form['action']).query))
            .to eq('org' => north.id, 'state_filters' => %w[unread])
          expect(form['data-action']).to include('submit->inbox-bulk-select#guardSubmit')
        end
      end

      it 'hands each action the question it asks across organisations, in the language of the page' do
        forms = page.css('.inbox-bulk form')

        expect(forms.pluck('data-inbox-bulk-select-confirm-param')).to eq(
          [I18n.t('views.all_inboxes.bulk.confirm_mark_read', number: '{number}', organisations: '{organisations}'),
           I18n.t('views.all_inboxes.bulk.confirm_archive', number: '{number}', organisations: '{organisations}')]
        )
        expect(forms.first['data-inbox-bulk-select-confirm-param']).to include('{number}', '{organisations}')
      end

      it 'has the way in for a phone behind "···", and nothing there that belongs to one organisation' do
        menu = page.at_css('.people-head details.more-menu')

        expect(menu.css('.more-menu__items > *').map { |item| item.text.strip })
          .to eq([I18n.t('views.organisations.notifications.index.select_rows')])
        expect(menu.at_css('button')['data-action']).to eq('click->inbox-bulk-select#startSelecting')
      end
    end

    it 'carries the title of the page above, not the one of an organisation' do
      expect(page.at_css('.people-head').text).to include(I18n.t('views.all_inboxes.title'))
    end

    it 'counts the unread rows of all organisations at "Ungelesen"' do
      Prosopite.pause { ticket_row(north, north_project, 'Schon gelesen', state: :read) }
      expect(page.at_css('.list-tab-bar__tabs').text).to match(/\b2\b/)
    end

    it 'opens a row in the list it stood in: the view of the page by default, the chosen view otherwise' do
      default_link = row_of(page, south_row).at_css('a.inbox-row__link')['href']
      expect(Rack::Utils.parse_nested_query(URI(default_link).query)).to eq('notification' => south_row.id)
      chosen_link = row_of(page(state_filters: %w[read unread]), south_row).at_css('a.inbox-row__link')['href']
      expect(Rack::Utils.parse_nested_query(URI(chosen_link).query)['state_filters']).to eq(%w[read unread])

      archived = Prosopite.pause { ticket_row(south, south_project, 'Abgelegt', state: :archived) }
      archived_link = row_of(page(state_filters: %w[archived]), archived).at_css('a.inbox-row__link')['href']
      expect(Rack::Utils.parse_nested_query(URI(archived_link).query)['state_filters']).to eq(%w[archived])
    end

    it 'lists in-app rows only, never the mail twin of a notification' do
      mailed = Prosopite.pause do
        ActsAsTenant.with_tenant(north) do
          create(:notification, recipient: user, organisation: north, project: north_project,
                                notifiable: north_row.notifiable, event_type: 'ticket_commented',
                                channel: 'email', state: :delivered)
        end
      end
      doc = page(view_mode: 'chronological')
      expect(listed_ids(doc)).to include(north_row.id)
      expect(listed_ids(doc)).not_to include(mailed.id)
    end

    it 'reads a type that does not exist and an unknown period as no filter' do
      doc = page(event_type: 'no_such_type', period: 'no_such_period')
      expect(listed_ids(doc)).to contain_exactly(north_row.id, south_row.id)
      expect(doc.css('.list-tab-bar__tabs a').pluck('href').join).not_to include('no_such_type')
    end

    it 'loads its next pages from /inbox and searches there' do
      doc = page
      expect(doc.at_css('[data-controller~="neo-endless-scroll"]')['data-neo-endless-scroll-url-value'])
        .to eq(all_inboxes_path)
      expect(doc.at_css('form.inbox-search')['action']).to eq(all_inboxes_path)
    end

    it 'redraws the tools and the view switch with a search, and only then' do
      expect(page.css('turbo-stream')).to be_empty

      get all_inboxes_path(search: 'Regal'), headers: { 'Turbo-Frame' => 'notifications_list_frame' }
      targets = Nokogiri::HTML(response.body).css('turbo-stream[action="replace"]').pluck('target')
      expect(targets).to contain_exactly('inbox_list_tools', 'inbox_view_switch')
    end

    it 'shows the archive across organisations' do
      archived = Prosopite.pause { ticket_row(south, south_project, 'Abgelegt', state: :archived) }
      doc = page(state_filters: %w[archived])
      expect(listed_ids(doc)).to eq([archived.id])
    end

    it 'searches the rows of every organisation by title' do
      expect(listed_ids(page(search: 'Regal'))).to eq([north_row.id])
    end

    it 'renders a row of every kind of subject without a tenant' do
      rows = Prosopite.pause do
        ActsAsTenant.with_tenant(north) do
          ProjectPermission.find_by!(user: user, project: north_project)
                           .update!(notes_access: 'read_write', documents_access: 'read_write')
          # A document reads its title from its current version, a tenanted
          # record the list's preload does not reach by itself.
          document = create(:document, project: north_project, organisation: north, creator: user)
          document.update!(current_version: create(:document_version, document: document, organisation: north,
                                                                      title: 'Rahmenvertrag'))
          subjects = [create(:note, project: north_project), document, north_project, north]
          subjects.map do |subject|
            create(:notification, recipient: user, organisation: north, project: (north_project unless subject == north),
                                  notifiable: subject, event_type: 'system_message', channel: 'in_app',
                                  state: :delivered)
          end
        end
      end
      Prosopite.pause { expect(listed_ids(page(view_mode: 'chronological'))).to include(*rows.map(&:id)) }
      expect(response.body).to include('Rahmenvertrag')
    end
  end

  describe 'one organisation of the list' do
    # Variant C (navigation plan D2): the select field narrows, the sidebar does not.
    # Every organisation of the sidebar opens it, with or without a narrowed list.
    it 'narrows the list to it and keeps every organisation in the sidebar as a way into it' do
      doc = page(org: north.id)
      expect(listed_ids(doc)).to eq([north_row.id])
      nav = doc.at_css('[data-all-inboxes-nav]')
      expect(nav.text).to include('Nordwind GmbH', 'Suedhang AG')
      south_link = nav.css('a').find { |a| a.text.include?('Suedhang AG') }
      expect(south_link['href']).to eq(organisation_root_path(organisation_id: south.id))
      expect(nav.css('a').pluck('href')).to all(satisfy { |href| !href.include?('org=') })
    end

    # North with two unread rows, south with one, a third organisation with none.
    context 'with different counts per organisation' do
      let(:quiet) { create(:organisation, name: 'Stille KG') }

      before do
        Prosopite.pause do
          ticket_row(north, north_project, 'Zweite Meldung')
          make_token_owner_a_member(user, quiet, projects: [project_in(quiet)])
        end
      end

      def nav_link(doc, name)
        doc.at_css('[data-all-inboxes-nav]').css('a').find { |a| a.text.include?(name) }
      end

      def count_at(link)
        link.text.squish[/\d+\z/]
      end

      it 'shows each organisation its own unread count in the sidebar, and none at zero' do
        doc = page
        expect(count_at(nav_link(doc, 'Nordwind GmbH'))).to eq('2')
        expect(count_at(nav_link(doc, 'Suedhang AG'))).to eq('1')
        expect(nav_link(doc, 'Stille KG').text.squish).to eq('Stille KG')
      end

      it 'names the counts in the select and offers the ids as values' do
        options = page.css('select#inbox-organisation option')
        expect(options.map(&:text)).to eq(['Alle Organisationen', 'Nordwind GmbH (2)', 'Stille KG', 'Suedhang AG (1)'])
        expect(options.pluck('value')).to eq(['', north.id, quiet.id, south.id])
      end

      it 'counts at "Ungelesen" what the chosen organisation holds, not all of them' do
        expect(page(org: south.id).at_css('#inbox_unread_count').text.strip).to eq('1')
        expect(page.at_css('#inbox_unread_count').text.strip).to eq('3')
      end

      it 'says of an organisation without rows that nothing matches, with the way back to all' do
        doc = page(org: quiet.id)
        expect(listed_ids(doc)).to be_empty
        expect(doc.at_css('.inbox-empty').text).to include(I18n.t('views.organisations.notifications.master_list.empty.no_match.title'))
        expect(doc.at_css('.inbox-empty a')['href']).to eq(all_inboxes_path)
      end
    end

    it 'marks "Alle Mitteilungen" with and without a narrowed list, never an organisation; the select marks the choice' do
      marks = lambda do |doc|
        doc.at_css('[data-all-inboxes-nav]').css('a').to_h { |a| [a.text.squish.sub(/ \d+\z/, ''), a['aria-current']] }
      end

      expect(marks.call(page)).to include(I18n.t('navigation.all_inboxes') => 'page', 'Nordwind GmbH' => nil,
                                          'Suedhang AG' => nil)

      doc = page(org: south.id)
      expect(marks.call(doc)).to include(I18n.t('navigation.all_inboxes') => 'page', 'Nordwind GmbH' => nil,
                                         'Suedhang AG' => nil)
      expect(doc.css('[data-all-inboxes-nav] a.sidebar-row--active').map { |a| a.text.squish.sub(/ \d+\z/, '') })
        .to eq([I18n.t('navigation.all_inboxes')])
      expect(doc.css('select#inbox-organisation option[selected]').pluck('value')).to eq([south.id])
      expect(page.css('select#inbox-organisation option[selected]')).to be_empty
    end

    it 'keeps the status view when an organisation is chosen in the select' do
      form = page(state_filters: %w[archived]).at_css('form[data-inbox-tool="organisation"]')
      expect(form['action']).to eq(all_inboxes_path)
      expect(form.css('input[type="hidden"][name="state_filters[]"]').pluck('value')).to eq(%w[archived])
    end

    it 'shows the archive of the chosen organisation' do
      archived = Prosopite.pause { ticket_row(south, south_project, 'Abgelegt', state: :archived) }
      Prosopite.pause { ticket_row(north, north_project, 'Auch abgelegt', state: :archived) }
      expect(listed_ids(page(org: south.id, state_filters: %w[archived]))).to eq([archived.id])
    end

    it 'keeps the organisation in the links of the status views' do
      hrefs = page(org: north.id).css('.list-tab-bar__tabs a').pluck('href')
      expect(hrefs).to all(include("org=#{north.id}"))
    end

    it 'answers an organisation of somebody else exactly like one that does not exist' do
      foreign = create(:organisation)
      get all_inboxes_path(org: foreign.id)
      expect(response).to have_http_status(:not_found)
      foreign_body = response.body

      get all_inboxes_path(org: SecureRandom.uuid)
      expect(response).to have_http_status(:not_found)
      expect(response.body).to eq(foreign_body)

      get all_inboxes_path(org: 'no-uuid')
      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'what the page must not show' do
    it "never lists another person's row" do
      colleague = create(:user)
      theirs = Prosopite.pause do
        make_token_owner_a_member(colleague, north, projects: [north_project])
        ticket_row(north, north_project, 'Nicht deins', recipient: colleague)
      end
      doc = page
      expect(listed_ids(doc)).to include(north_row.id)
      expect(listed_ids(doc)).not_to include(theirs.id)
      expect(response.body).not_to include('Nicht deins')
    end

    it 'drops the rows of a project the person lost' do
      hidden_project = project_in(south, name: 'Geheim')
      Prosopite.pause { ticket_row(south, hidden_project, 'Hinter der Tuer') }
      doc = page
      expect(listed_ids(doc)).to contain_exactly(north_row.id, south_row.id)
      expect(response.body).not_to include('Hinter der Tuer')
    end

    it 'drops the rows of an archived project' do
      ActsAsTenant.with_tenant(south) { south_project.update!(archived_at: 1.day.ago) }
      expect(listed_ids(page)).to eq([north_row.id])
    end

    it 'drops an organisation the person was deactivated in, rows and name' do
      third = create(:organisation, name: 'Dritte KG')
      Prosopite.pause do
        project = project_in(third)
        make_token_owner_a_member(user, third, projects: [project])
        ticket_row(third, project, 'Aus alter Zeit')
        Membership.find_by(user: user, organisation: third).update!(active: false)
      end
      doc = page
      expect(listed_ids(doc)).to contain_exactly(north_row.id, south_row.id)
      expect(response.body).not_to include('Dritte KG', 'Aus alter Zeit')
    end
  end

  describe 'the session' do
    it 'keeps working in the organisation it was in' do
      get organisation_notifications_path(north, state_filters: %w[read unread])
      expect(session[:current_organisation_id]).to eq(north.id)

      page(org: south.id)
      expect(session[:current_organisation_id]).to eq(north.id)
    end
  end

  describe 'who gets the page' do
    it 'sends a person with one organisation to the inbox of that organisation' do
      Membership.find_by(user: user, organisation: south).update!(active: false)
      get all_inboxes_path
      expect(response).to redirect_to(organisation_notifications_path(north))
    end

    it 'sends a person without any organisation where such a person belongs, not to an empty list' do
      sign_out user
      sign_in create(:user)
      get all_inboxes_path
      expect(response).to redirect_to(select_organisation_path)
    end

    it 'asks a visitor to sign in' do
      sign_out user
      get all_inboxes_path
      expect(response).to redirect_to(new_user_session_path)
    end
  end

  # Switched on, a conversation row of the list names its conversation (Conversations::RowFacts,
  # read inside the tenant-free read of this page, per organisation under its tenant), at a
  # cost per organisation, never per row; and the list holds no id of a conversation.
  describe 'conversation rows, switched on', :conversations_on do
    let(:colleague) { create(:user, first_name: 'Kai', last_name: 'Kollege') }

    def conversation_rows(org, count, from: 0)
      Prosopite.pause do
        Array.new(count) do |n|
          conversation_notification_row(organisation: org, recipient: user, author: colleague, title: "Gespraech #{org.name} #{n + from}").first
        end
      end
    end

    it 'names them by their conversation, with as many statements for ten rows as for two' do
      statements = -> { capture_sql { get all_inboxes_path(view_mode: 'chronological') }.size }
      rows = conversation_rows(south, 1) + conversation_rows(north, 1)
      get all_inboxes_path(view_mode: 'chronological') # warm-up: caches of the first request
      with_two = statements.call
      titles = Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }
      expect(titles).to include('Gespraech Suedhang AG 0', 'Gespraech Nordwind GmbH 0')

      rows += conversation_rows(south, 4, from: 1) + conversation_rows(north, 4, from: 1)
      with_ten = statements.call

      doc = Nokogiri::HTML(response.body)
      expect(doc.css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech Suedhang AG 4')
      expect(doc.css('.inbox-row__meta-text').map(&:text)).to include(start_with('Suedhang AG · Kai Kollege: '))
      expect(rows.size).to eq(10)
      expect(with_ten).to eq(with_two)
      rows.each { |row| expect(response.body).not_to include(row.notifiable_id) }
    end

    it 'draws them by their event once conversations are switched off' do
      conversation_rows(south, 1)
      get all_inboxes_path(view_mode: 'chronological')
      expect(Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech Suedhang AG 0')

      switch_conversations(on: false)
      get all_inboxes_path(view_mode: 'chronological')

      expect(response.body).not_to include('Gespraech Suedhang AG 0')
      expect(Nokogiri::HTML(response.body).css('.inbox-row__kind')).to be_empty
    end
  end

  # The switch of one organisation (organisations.conversations_enabled), with
  # LALABASE_CONVERSATIONS unset: north is switched on, south is not. A conversation row of
  # north names its conversation, one of south its event, at a cost per organisation, never
  # per row; and the kind icon follows the person who looks, on every row or on none.
  describe 'conversation rows, the switch of one organisation' do
    let(:colleague) { create(:user, first_name: 'Kai', last_name: 'Kollege') }
    let(:event_title) { I18n.t('views.organisations.notifications.event_short.conversation_posted') }

    before do
      switch_conversations(on: false)
      north.update!(conversations_enabled: true)
    end

    def conversation_rows(org, count, from: 0)
      Prosopite.pause do
        Array.new(count) do |n|
          conversation_notification_row(organisation: org, recipient: user, author: colleague, title: "Gespraech #{org.name} #{n + from}").first
        end
      end
    end

    it 'names a row of the organisation that is on by its conversation and one of the other by its event, as many statements for ten rows as for two' do
      statements = -> { capture_sql { get all_inboxes_path(view_mode: 'chronological') }.size }
      south_first = conversation_rows(south, 1)
      rows = south_first + conversation_rows(north, 1)
      get all_inboxes_path(view_mode: 'chronological') # warm-up: caches of the first request
      with_two = statements.call
      doc = Nokogiri::HTML(response.body)
      titles = doc.css('.inbox-row__title').map { |node| node.text.strip }
      expect(titles).to include('Gespraech Nordwind GmbH 0')
      expect(titles).not_to include('Gespraech Suedhang AG 0')
      expect(row_of(doc, south_first.first).at_css('.inbox-row__title').text.strip).to eq(event_title)

      rows += conversation_rows(south, 4, from: 1) + conversation_rows(north, 4, from: 1)
      with_ten = statements.call

      doc = Nokogiri::HTML(response.body)
      expect(doc.css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech Nordwind GmbH 4')
      expect(response.body).not_to include('Gespraech Suedhang AG')
      expect(rows.size).to eq(10)
      expect(with_ten).to eq(with_two)
      rows.each { |row| expect(response.body).not_to include(row.notifiable_id) }
    end

    it 'reads the bundles of both organisations with as many statements for ten as for two' do
      statements = -> { capture_sql { get all_inboxes_path }.size }
      rows = conversation_rows(south, 1) + conversation_rows(north, 1)
      get all_inboxes_path # warm-up: caches of the first request
      with_two = statements.call
      expect(Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech Nordwind GmbH 0')

      rows += conversation_rows(south, 4, from: 1) + conversation_rows(north, 4, from: 1)
      with_ten = statements.call

      expect(Nokogiri::HTML(response.body).css('.inbox-row__title').map { |node| node.text.strip }).to include('Gespraech Nordwind GmbH 4')
      expect(rows.size).to eq(10)
      expect(with_ten).to eq(with_two)
    end

    it 'opens a conversation row of the organisation that is on in the lane, and lets one of the other leave the page' do
      north_row = conversation_rows(north, 1).first
      south_row_of_conversation = conversation_rows(south, 1).first
      doc = page(view_mode: 'chronological')

      expect(row_of(doc, north_row).css('a[data-turbo-frame="ticket_pane"]')).not_to be_empty
      expect(row_of(doc, south_row_of_conversation).css('a[data-turbo-frame]').map { |link| link['data-turbo-frame'] })
        .to all(eq('_top'))
      expect(row_of(doc, south_row_of_conversation).css('a[data-turbo-frame]')).not_to be_empty
    end

    it 'draws the kind icon on every row for a person with an organisation that is on, on none once no organisation is on' do
      conversation_rows(south, 1)
      doc = page(view_mode: 'chronological')
      expect(doc.css('.inbox-row').size).to eq(3)
      expect(doc.css('.inbox-row .inbox-row__kind').size).to eq(3)
      expect(row_of(doc, south_row).at_css('.inbox-row__kind')).to be_present

      north.update!(conversations_enabled: false)
      doc = page(view_mode: 'chronological')

      expect(doc.css('.inbox-row').size).to eq(3)
      expect(doc.css('.inbox-row__kind')).to be_empty
    end

    it 'offers "+ Nachricht" while an organisation of the person is on, and not once none is' do
      expect(page.at_css('.people-head a[data-inbox-new-message]')).to be_present

      north.update!(conversations_enabled: false)

      expect(page.at_css('.people-head a[data-inbox-new-message]')).to be_nil
      expect(response.body).not_to include('new=conversation')
    end
  end
end
