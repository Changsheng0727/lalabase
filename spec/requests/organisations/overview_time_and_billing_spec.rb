# frozen_string_literal: true

require 'rails_helper'

# The widget "Zeit und Abrechnung" of the overview (plan of the overview 5.3): every figure is the
# sum of the list its link opens. Mine this week: only my bookings, only this week. Not billed:
# both unbilled buckets of every booking the viewer may see, and the part older than
# UNBILLED_AGEING_DAYS days. Runs on the wall clock: the dates are counted from the real week.
RSpec.describe 'Overview widget "Zeit und Abrechnung"', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:colleague) { create(:user) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Projekt X') } }
  let(:monday) { Date.current.beginning_of_week }

  before do
    switch_conversations(on: false)
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause do
      make_token_owner_a_member(reader, organisation, projects: [project])
      make_token_owner_a_member(colleague, organisation, projects: [project])
      # Time access through the role: an account admin reads every project's hours.
      Membership.find_by!(user: reader, organisation: organisation)
                .update!(role: create(:role, organisation: organisation, title: 'account_admin'))
      create(:overview_configuration, user: reader, organisation: organisation,
                                      layout: [{ 'widgets' => %w[time_and_billing] }])
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  # Stored as the booking door stores a day: midnight of that date.
  def book(minutes, on:, creator: reader, billed: false, group: nil, in_project: project, in_organisation: organisation)
    Prosopite.pause do
      create(:time_session, project: in_project, organisation: in_organisation, creator: creator, billed: billed,
                            time_session_group: group, duration: minutes, occurred_on: on.in_time_zone.beginning_of_day)
    end
  end

  def widget
    sign_in reader
    get organisation_root_path(organisation)
    expect(response).to have_http_status(:ok)
    node = Nokogiri::HTML(response.body).at_css('[data-overview-time-and-billing]')
    raise 'no time widget on the page' unless node

    node
  end

  def figure(node, name)
    node.at_css("[data-figure='#{name}']")
  end

  # The bookings the linked list shows, one line each.
  def listed_ids(href)
    get href
    expect(response).to have_http_status(:ok)
    booking_line = /\Atime_session_(\h{8}-\h{4}-\h{4}-\h{4}-\h{12})\z/
    Nokogiri::HTML(response.body).css('[id^="time_session_"]').filter_map { |line| line['id'][booking_line, 1] }
  end

  def hours_text(hours)
    ActiveSupport::NumberHelper.number_to_rounded(hours, precision: 1, locale: :de)
  end

  it 'shows my hours of this week, from Monday on, and links to exactly those bookings' do
    first_of_week = book(90, on: monday)
    today = book(30, on: Date.current)
    billed = book(60, on: Date.current, billed: true) # every state counts: these are hours I worked
    book(600, on: monday - 1) # Sunday: last week
    book(240, on: Date.current, creator: colleague) # not mine

    node = widget
    link = figure(node, 'week_hours')

    expect(link.text.squish).to eq("#{hours_text(3.0)} h")
    expect(listed_ids(link['href'])).to contain_exactly(first_of_week.id, today.id, billed.id)
  end

  it 'names the average of my four full weeks before this one' do
    book(480, on: monday - 2.weeks)        # 8 h in the window
    book(120, on: monday - 4.weeks)        # 2 h, first day of the window
    book(1440, on: monday - 4.weeks - 1)   # the Sunday before: outside
    book(60, on: monday)                   # this week: outside

    expect(figure(widget, 'average').text.squish)
      .to eq("#{I18n.t('overview.time_and_billing.average', weeks: 4)} #{hours_text(2.5)} h")
  end

  it 'sums the unbilled hours of everybody I may see and links to exactly those bookings, over all time' do
    loose = book(90, on: 40.days.ago.to_date)
    grouped = book(30, on: 2.days.ago.to_date, creator: colleague,
                       group: Prosopite.pause { create(:time_session_group, organisation: organisation, creator: reader) })
    book(600, on: 3.days.ago.to_date, billed: true)
    elsewhere = create(:organisation)
    ActsAsTenant.with_tenant(elsewhere) do
      book(900, on: 3.days.ago.to_date, in_organisation: elsewhere,
                in_project: create(:project, organisation: elsewhere))
    end

    link = figure(widget, 'unbilled_hours')

    expect(link.text.squish).to eq("#{hours_text(2.0)} h")
    expect(listed_ids(link['href'])).to contain_exactly(loose.id, grouped.id)
  end

  it 'names the unbilled hours older than UNBILLED_AGEING_DAYS days and links to exactly those' do
    days = Overview::TimeAndBillingComponent::UNBILLED_AGEING_DAYS
    old = book(90, on: Date.current - (days + 1))
    book(30, on: Date.current - days) # exactly 30 days: not older
    book(600, on: Date.current - (days + 5), billed: true)

    link = figure(widget, 'aged_unbilled_hours')

    expect(link.text.squish).to eq(I18n.t('overview.time_and_billing.aged_html', hours: "#{hours_text(1.5)} h", days: days))
    expect(listed_ids(link['href'])).to contain_exactly(old.id)
  end

  it 'leaves the older part out while nothing waited that long' do
    book(90, on: Date.current - 1)

    node = widget

    expect(figure(node, 'unbilled_hours')).to be_present
    expect(figure(node, 'aged_unbilled_hours')).to be_nil
  end

  describe 'the bars of my week' do
    # A Thursday, so the week has weekdays before today and after it.
    around { |example| travel_to(Time.zone.local(2026, 12, 10, 12)) { example.run } }

    def bar_states(node)
      node.css('[data-week-bars] [data-bar-state]').map { |bar| bar['data-bar-state'] }
    end

    it 'draws a bar per weekday for somebody who books regularly, a day before today without an entry as missing' do
      book(60, on: Date.new(2026, 12, 7))  # Monday
      book(60, on: Date.new(2026, 12, 9))  # Wednesday
      book(60, on: Date.new(2026, 12, 3))  # last Thursday: the third booked weekday of the last ten

      node = widget

      # Monday booked, Tuesday missing, Wednesday booked, Thursday today, Friday ahead; no weekend.
      expect(bar_states(node)).to eq(%w[booked missing booked today ahead])
      expect(node.at_css('[data-bar-state="missing"]').text).to include(I18n.t('overview.time_and_billing.no_entry_day', day: 'Di'))
    end

    it 'draws a weekend day only when it holds hours' do
      [Date.new(2026, 12, 7), Date.new(2026, 12, 8), Date.new(2026, 12, 9)].each { |day| book(60, on: day) }
      book(60, on: Date.new(2026, 12, 6)) # last Sunday: last week, not drawn

      expect(bar_states(widget)).to eq(%w[booked booked booked today ahead])
    end

    it 'draws no bars for somebody who booked on fewer than MIN_BOOKED_WEEKDAYS of the last ten weekdays' do
      book(60, on: Date.new(2026, 12, 7))
      book(60, on: Date.new(2026, 12, 9))
      book(60, on: Date.new(2026, 11, 20)) # eleven weekdays back: outside

      node = widget

      expect(figure(node, 'week_hours')).to be_present
      expect(node.at_css('[data-week-bars]')).to be_nil
    end
  end

  it 'is not drawn for a member without time access' do
    Prosopite.pause do
      Membership.find_by!(user: reader, organisation: organisation)
                .update!(role: create(:role, organisation: organisation, title: 'member'))
    end
    book(90, on: Date.current)

    sign_in reader
    get organisation_root_path(organisation)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('turbo-frame#overview')).to be_present
    expect(page.at_css('[data-overview-time-and-billing]')).to be_nil
  end
end
