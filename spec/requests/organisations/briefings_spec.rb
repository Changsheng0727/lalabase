# frozen_string_literal: true

require 'rails_helper'

# What: Organisation overview (briefings#show) — the configurable-widget render path.
# Type: Request spec (full stack: auth, layout cascade, widget render).
# Why:  Pins the two things the B3 wiring must get right end-to-end: (1) the org root renders the
#       configurable overview (default layout = converted widgets) instead of the old hardcoded view;
#       (2) D1 — the "no time access -> redirect to inbox" guard is GONE, so a member without time
#       access still gets the overview (200) and the widgets self-gate (activity/projects show,
#       the time-tracking week widgets are hidden).
RSpec.describe 'Organisations::Briefings', type: :request do
  let(:organisation) { create(:organisation) }
  let(:admin_role) { create(:role, organisation: organisation, title: 'account_admin') }
  let(:member_role) { create(:role, organisation: organisation, title: 'member') }
  let(:admin) { create(:user) }
  let(:member) { create(:user) }

  let!(:admin_membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: admin, organisation: organisation, role: admin_role, active: true)
    end
  end

  let!(:member_membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: member, organisation: organisation, role: member_role, active: true)
    end
  end

  let!(:project) do
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Projekt Alpha') }
  end

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  describe 'GET #show (organisation overview)' do
    it 'renders the configurable overview with the default widgets for an admin' do
      sign_in admin
      get organisation_root_path(organisation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t('overview.widgets.since_last_visit'))
      expect(response.body).to include(I18n.t('dashboard.briefing.sections.projects.title'))
      expect(response.body).to include(I18n.t('overview.widgets.time_and_billing'))
    end

    it 'no longer redirects a member without time access to the inbox (D1) and self-gates the widgets' do
      sign_in member
      get organisation_root_path(organisation)

      expect(response).to have_http_status(:ok)
      # "Since the last visit" and the projects carry no permission -> visible even without time access.
      expect(response.body).to include(I18n.t('overview.widgets.since_last_visit'))
      # The time widget IS permission-gated (time_sessions:read in any project) -> hidden here.
      expect(response.body).not_to include(I18n.t('overview.widgets.time_and_billing'))
    end

    # The portfolio widgets (Lane C) render in the default layout. This pins the route-bearing list
    # renders end-to-end (the ticket path + the address of an unread row in "today"), which the
    # component specs deliberately skip (render_inline has no working routes).
    it 'renders the portfolio widgets incl. the route-bearing ticket + mention rows for an admin' do
      ActsAsTenant.with_tenant(organisation) do
        ticket = create(:ticket, project: project, title: 'Mein offenes Ticket')
        ticket.assignees << admin
        # Priority/status come from the per-project custom attributes; set raw values (no definition
        # needed for display) via update_columns to bypass attribute validation in this render test.
        ticket.update_columns(custom_attributes: ticket.custom_attributes.merge('status' => 'In Arbeit', 'priority' => 'Hoch'))
        create(:notification, recipient: admin, actor: member, organisation: organisation,
                              notifiable: ticket, channel: 'in_app', event_type: 'mention')
      end

      sign_in admin
      get organisation_root_path(organisation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t('overview.widgets.follow_up'))            # follow_up
      expect(response.body).to include(I18n.t('overview.widgets.my_recent_items'))      # my_recent_items
      expect(response.body).to include(I18n.t('overview.widgets.time_and_billing'))     # time_and_billing
      expect(response.body).to include('Mein offenes Ticket')                           # today: high priority row (ticket route resolves)
      expect(response.body).to include('In Arbeit')                                     # ticket sub-line: status value
      expect(response.body).to include('Hoch')                                          # ticket sub-line: priority value
      expect(response.body).to include(member.display_name)                             # today: unread mention row (its address resolves)
    end

    it 'gates the time-tracking billing widget for a member without time access, and the rest of the page stays' do
      sign_in member
      get organisation_root_path(organisation)

      expect(response).to have_http_status(:ok)
      # Carry no permission, so they stand: the proof that the page was drawn at all.
      expect(response.body).to include(I18n.t('overview.widgets.today'))
      expect(response.body).to include(I18n.t('dashboard.briefing.sections.projects.title'))
      expect(response.body).not_to include(I18n.t('overview.widgets.time_and_billing')) # time-gated -> hidden
      expect(response.body).not_to include(I18n.t('overview.time_and_billing.unbilled')) # the hours, time-gated
    end

    # The default layout (Overview::WidgetRegistry::SYSTEM_DEFAULT_LAYOUT), and the widget "my open
    # tickets" with the due buckets the default held until 2026-12-07 (now a stored layout here). The
    # ticket rows need routes, so what the list draws of its buckets is pinned here, on the page.
    # "Today" has a spec of its own: spec/requests/organisations/overview_today_spec.rb.
    describe 'the default layout' do
      # Paused: an example that builds seven tickets repeats the per-record queries of their callbacks,
      # and the detector is here for the page, not for the setup.
      def assigned_ticket(title, due_date: nil)
        Prosopite.pause do
          ticket = create(:ticket, project: project, organisation: organisation, creator: admin, title: title)
          ticket.assignees << admin
          attributes = ticket.custom_attributes.merge('due_date' => due_date&.iso8601).compact
          ticket.update_columns(custom_attributes: attributes)
          ticket
        end
      end

      # The entry of "my open tickets" that the default held from 2026-12-04 to 2026-12-07.
      def store_bucket_widget
        Prosopite.pause do
          create(:overview_configuration, user: admin, organisation: organisation,
                                          layout: [{ 'widgets' => [{ 'key' => 'my_open_tickets', 'units' => 4,
                                                                     'group_keys' => %w[overdue due_today due_this_week all_open],
                                                                     'deduplicate' => true }] }])
        end
      end

      def widget_text(title_key)
        heading = Nokogiri::HTML(response.body).css('h2').find { |node| node.text.strip == I18n.t(title_key) }
        raise "no widget headed #{I18n.t(title_key).inspect} on the page" unless heading

        # A widget is one <div>: its heading line and its content.
        heading.parent.parent.text.squish
      end

      it 'draws my open tickets by urgency: what is overdue first, then the rest, and no empty bucket' do
        ActsAsTenant.with_tenant(organisation) do
          store_bucket_widget
          assigned_ticket('Seit gestern faellig', due_date: Date.current - 1)
          assigned_ticket('Ohne Termin')
        end

        sign_in admin
        get organisation_root_path(organisation)

        text = widget_text('overview.widgets.my_open_tickets')
        overdue = "#{I18n.t('overview.my_open_tickets.group_overdue')} (1)"
        rest = "#{I18n.t('overview.my_open_tickets.group_all_open_rest')} (1)"
        expect(text).to include(overdue, rest)
        expect(text.index(overdue)).to be < text.index(rest)
        # Each ticket once: the overdue one stands under its heading and not again under the rest.
        expect(text.scan('Seit gestern faellig').size).to eq(1)
        expect(text.index('Seit gestern faellig')).to be < text.index(rest)
        expect(text.index('Ohne Termin')).to be > text.index(rest)
        # Nothing is due today or later this week: those buckets are not drawn, not even as "none".
        expect(text).not_to include(I18n.t('overview.my_open_tickets.group_due_today'))
        expect(text).not_to include(I18n.t('overview.my_open_tickets.group_due_this_week'))
        expect(text).not_to include(I18n.t('overview.my_open_tickets.group_all_open'))
      end

      it 'draws one plain list while nothing is due' do
        ActsAsTenant.with_tenant(organisation) do
          store_bucket_widget
          assigned_ticket('Ohne Termin')
        end

        sign_in admin
        get organisation_root_path(organisation)

        text = widget_text('overview.widgets.my_open_tickets')
        expect(text).to include('Ohne Termin')
        expect(text).not_to include(I18n.t('overview.my_open_tickets.group_all_open_rest'))
        expect(text).not_to include(I18n.t('overview.my_open_tickets.group_all_open'))
        expect(text).not_to include(I18n.t('overview.my_open_tickets.group_overdue'))
      end

      it 'says once that nothing is open, without a heading per empty bucket' do
        ActsAsTenant.with_tenant(organisation) { store_bucket_widget }
        sign_in admin
        get organisation_root_path(organisation)

        expect(widget_text('overview.widgets.my_open_tickets')).to eq(
          "#{I18n.t('overview.widgets.my_open_tickets')} #{I18n.t('overview.tickets.empty')}"
        )
      end

      it 'ends with what is new, not with the key figures or the feed of events' do
        sign_in admin
        get organisation_root_path(organisation)

        headings = Nokogiri::HTML(response.body).css('turbo-frame#overview h2').map { |node| node.text.strip }
        expect(headings.map { |heading| heading.split(' · ').first }).to eq(
          %w[today time_and_billing follow_up my_recent_items since_last_visit]
            .map { |key| I18n.t("overview.widgets.#{key}") }
            .insert(2, I18n.t('dashboard.briefing.sections.projects.title'))
        )
        expect(headings).not_to include(I18n.t('overview.widgets.org_stats_cards'))
        expect(headings).not_to include(I18n.t('dashboard.briefing.sections.activity.title'))
      end

      it 'does not repeat the inbox or draw the hours a second time' do
        sign_in admin
        get organisation_root_path(organisation)

        headings = Nokogiri::HTML(response.body).css('turbo-frame#overview h2').map { |node| node.text.strip }
        expect(headings).to include(I18n.t('overview.widgets.today'))
        # "Today" holds the unread mentions; a widget of its own for them stood empty on most days.
        expect(headings).not_to include(I18n.t('overview.widgets.my_mentions'), I18n.t('overview.widgets.my_open_tickets'))
        expect(headings).not_to include(I18n.t('overview.widgets.recent_notifications'))
        # "Time and billing" holds my week and the hours not billed yet; the week figure, the chart and
        # the billing stages stood beside it until 2026-12-08.
        expect(headings).to include(I18n.t('overview.widgets.time_and_billing'))
        expect(headings).not_to include(I18n.t('overview.widgets.billing_overview'))
        expect(response.body).not_to include('id="overview_widget_my_week_chart"')
        expect(response.body).not_to include('id="overview_widget_my_week_stats"')
      end

      # The list of a bucket is cut at the limit (five rows unless set). Until 2026-12-04 the number
      # beside a bucket counted the rows: "Overdue (5)" above five of six.
      it 'counts the tickets of a bucket beside its name, not the rows the limit left' do
        ActsAsTenant.with_tenant(organisation) do
          store_bucket_widget
          6.times { |i| assigned_ticket("Ueberfaellig #{i}", due_date: Date.current - 1 - i) }
          assigned_ticket('Ohne Termin')
        end

        sign_in admin
        get organisation_root_path(organisation)

        text = widget_text('overview.widgets.my_open_tickets')
        expect(text).to include("#{I18n.t('overview.my_open_tickets.group_overdue')} (6)")
        expect(text.scan(/Ueberfaellig \d/).size).to eq(Dashboards::LayoutEngine::DEFAULT_ITEM_LIMIT)
        # Longest overdue first.
        expect(text).to include('Ueberfaellig 5')
        expect(text).not_to include('Ueberfaellig 0')
      end

      it 'counts them on the pills of the tabs view as well' do
        ActsAsTenant.with_tenant(organisation) do
          create(:overview_configuration, user: admin, organisation: organisation,
                                          layout: [{ 'widgets' => [{ 'key' => 'my_open_tickets', 'display_mode' => 'tabs',
                                                                     'group_keys' => %w[overdue all_open] }] }])
          6.times { |i| assigned_ticket("Ueberfaellig #{i}", due_date: Date.current - 1 - i) }
          assigned_ticket('Ohne Termin')
        end

        sign_in admin
        get organisation_root_path(organisation)

        pills = Nokogiri::HTML(response.body).css('[data-tabs-target="tab"]').to_h do |pill|
          [pill['data-tab-id'], pill.at_css('span').text.strip]
        end
        # Each pill is a filter of its own: the catch-all counts the overdue tickets too.
        expect(pills).to eq('overdue' => '6', 'all_open' => '7')
      end

      it 'leaves a stored layout alone: who arranged the page keeps it' do
        ActsAsTenant.with_tenant(organisation) do
          create(:overview_configuration, user: admin, organisation: organisation,
                                          layout: [{ 'widgets' => %w[recent_notifications my_open_tickets] }])
          assigned_ticket('Seit gestern faellig', due_date: Date.current - 1)
        end

        sign_in admin
        get organisation_root_path(organisation)

        headings = Nokogiri::HTML(response.body).css('turbo-frame#overview h2').map { |node| node.text.strip }
        expect(headings).to eq([I18n.t('overview.widgets.recent_notifications'), I18n.t('overview.widgets.my_open_tickets')])
        # The widget without settings is the one plain list it was: no buckets.
        text = widget_text('overview.widgets.my_open_tickets')
        expect(text).to include('Seit gestern faellig')
        expect(text).not_to include(I18n.t('overview.my_open_tickets.group_overdue'))
      end
    end

    # Regression: the per-project portfolio table sums billing hours over ALL time (no occurred_on
    # filter — see DailyBriefing#projects_overview). The drill-down links into "Zeiten" must
    # therefore carry date_range=all, otherwise the controller defaults to 'this_month' and the
    # drilled-down total no longer matches the figure the widget showed.
    it 'drills the not-billed column down to ALL times so the destination matches the widget figure' do
      ActsAsTenant.with_tenant(organisation) do
        group = create(:time_session_group, organisation: organisation, creator: admin)
        # in_billing: billed=false, group set; occurred two months ago -> outside the old 'this_month' default.
        create(:time_session, project: project, organisation: organisation, creator: admin,
                              time_session_group: group, billed: false, duration: 120, occurred_on: 2.months.ago)
        # without_billing: billed=false, no group.
        create(:time_session, project: project, organisation: organisation, creator: admin,
                              billed: false, duration: 90, occurred_on: 2.months.ago)
      end

      sign_in admin
      get organisation_root_path(organisation)

      expect(response).to have_http_status(:ok)
      # Both per-project drill-down links and the now-clickable footer totals must scope to all time.
      expect(response.body).to include('date_range=all')
      expect(response.body).to include('status_filters%5B%5D=in_billing')
      expect(response.body).to include('status_filters%5B%5D=without_billing')
      expect(response.body).to include("project_id_filter=#{project.id}")
    end
  end
end
