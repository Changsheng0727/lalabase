# frozen_string_literal: true

require 'rails_helper'

# What:  the surfaces beside the two inbox lists that list or count the
#        notifications of one organisation (the bell, the briefing, the two
#        overview widgets), and those that count everything unread on purpose
#        (the cockpit, the counts of a project).
# Why:   where conversations are switched on in an organisation, a message has a
#        place of its own with a count of its own. A surface of the
#        notifications that still listed or counted its row said one number
#        where the inbox it links to shows another. The cockpit and the
#        switcher stand above the two places and keep counting both; a count of
#        one project never held a message, because a conversation names none.
# How:   one reader with three unread rows about tickets and one unread row
#        about a conversation, in an organisation that is on and in one that is
#        off (the organisation's own switch, the variable of the instance unset).
RSpec.describe 'The surfaces of the notifications without the rows of conversations', :ci_guard, type: :component do
  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Sued GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }

  before do
    switch_conversations(on: false)
    Prosopite.pause # the fixtures and the components repeat reads that are not this spec's
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  def mix_in(org)
    project = in_org(org) do
      create(:membership, user: reader, organisation: org, role: create(:admin_role, organisation: org), active: true)
      create(:project, organisation: org)
    end
    { project: project,
      tickets: unread_ticket_rows(recipient: reader, project: project, count: 3),
      conversation_row: unread_conversation_rows(organisation: org, recipient: reader, author: author).first.first }
  end

  def briefing(org) = Dashboard::DailyBriefing.new(user: reader, organisation: org)

  describe 'the bell (NeoNotificationDropdownComponent)' do
    def bell(org)
      in_org(org) do
        component = NeoNotificationDropdownComponent.new(user: reader, organisation: org, limit: 10)
        render_inline(component)
        [page.all('[data-notification-id]', visible: :all).map { |node| node['data-notification-id'] },
         component.send(:unread_count)]
      end
    end

    it 'lists and counts the notifications only where conversations are on' do
      mix = mix_in(on)

      listed, count = bell(on)

      expect(listed).to match_array(mix[:tickets].map(&:id))
      expect(count).to eq(3)
    end

    it 'lists and counts both where conversations are off' do
      mix = mix_in(off)

      listed, count = bell(off)

      expect(listed).to match_array(mix[:tickets].map(&:id) + [mix[:conversation_row].id])
      expect(count).to eq(4)
    end
  end

  describe 'the briefing (Dashboard::DailyBriefing)' do
    it 'counts the notifications only where on, and both where off' do
      mix_in(on)
      mix_in(off)

      counts = [on, off].map { |org| in_org(org) { briefing(org).unread_notifications_count } }

      expect(counts).to eq([3, 4])
    end

    it 'counts per project as before: a conversation names no project' do
      mixes = [on, off].map { |org| mix_in(org) }

      per_project = [on, off].zip(mixes).map do |org, mix|
        in_org(org) { briefing(org).projects_overview.to_h { |entry| [entry[:project].id, entry[:unread_count]] } }
          .slice(mix[:project].id)
      end

      expect(per_project).to eq(mixes.map { |mix| { mix[:project].id => 3 } })
    end
  end

  describe 'the unread summary of the overview (Overview::UnreadSummaryComponent)' do
    it 'counts the notifications only where on, and both where off' do
      mix_in(on)
      mix_in(off)

      counts = [on, off].map do |org|
        in_org(org) { Overview::UnreadSummaryComponent.new(organisation: org, user: reader, briefing: briefing(org)).send(:unread_count) }
      end

      expect(counts).to eq([3, 4])
    end
  end

  describe 'the latest notifications of the overview (Overview::RecentNotificationsComponent)' do
    def latest(org)
      in_org(org) do
        Overview::RecentNotificationsComponent.new(organisation: org, user: reader, briefing: briefing(org), limit: 10)
                                              .send(:notifications).map(&:id)
      end
    end

    it 'lists the notifications only where on, and both where off' do
      on_mix = mix_in(on)
      off_mix = mix_in(off)

      expect(latest(on)).to match_array(on_mix[:tickets].map(&:id))
      expect(latest(off)).to match_array(off_mix[:tickets].map(&:id) + [off_mix[:conversation_row].id])
    end
  end

  # Above the two places of an organisation: everything unread, as before.
  describe 'the counts that stand above the two places' do
    it 'count both: the cockpit tiles, the inbox rule and the number of the switcher' do
      mix_in(on)
      mix_in(off)

      aggregate_failures do
        expect(Dashboard::CrossOrgActionSummary.new(user: reader, importance: 'all').unread_counts)
          .to eq(on.id => 4, off.id => 4)
        expect([on, off].map { |org| in_org(org) { reader.unread_notifications_count(org) } }).to eq([4, 4])
        expect(Notifications::UnreadSignals.counts_for(reader, except: nil)).to eq(on.id => 4, off.id => 4)
      end
    end
  end

  describe 'the counts of one project' do
    it 'are what they were: the card, the stat card and the dot in the sidebar' do
      mix = mix_in(on)
      project = mix[:project]

      in_org(on) do
        aggregate_failures do
          expect(Dashboard::NotificationsComponent.new(project: project, user: reader).send(:unread_count)).to eq(3)
          expect(Dashboard::StatsCardsComponent.new(project: project, user: reader).send(:compute_notifications)[:value]).to eq(3)
          expect(SidebarProjectGroupingService.new(reader, on, projects: [project]).send(:unread_project_ids, [project]))
            .to eq(Set[project.id])
          expect(Notification.inbox_unread(reader, on).count).to eq(4)
        end
      end
    end
  end
end
