# frozen_string_literal: true

require 'rails_helper'

# What:  On a touch screen no hover style applies, not even to the element a finger has
#        just tapped, and what a mouse finds by hovering stands there from the start.
# Type:  System spec with two browsers: a tablet held sideways (no hover, a coarse
#        pointer: LocalChrome.with_touch) and the faithful desktop browser with a mouse,
#        which shows that the first one is not green in a vacuum.
# Why:   A touch browser keeps the element it tapped in :hover until the next tap
#        elsewhere. Tailwind 3 writes `hover:` without a media query, so until 2026-12-07
#        a tapped row kept its hover tint and read as selected; the stylesheets did the
#        same. The actions of a booking were hidden until group-hover, and a finger saw
#        them only after tapping the row. The static half, which reads every class list
#        and stylesheet: spec/architecture/hover_only_with_a_mouse_guard_spec.rb.
#
# The tablet still has a mouse underneath (WebDriver moves one), so "hovering" a row
# puts it in :hover exactly as a tap does on a real tablet; only the media queries say
# touch. Every example asks the row for :hover first, so what follows is the query's.
RSpec.describe 'Hover on touch screens', type: :system do
  include ActionView::RecordIdentifier

  before { Prosopite.pause }
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:user) { create(:user) }

  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: admin_role, active: true)
    end
  end

  let(:project) do
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) }
  end

  let!(:time_session) do
    ActsAsTenant.with_tenant(organisation) do
      create(:time_session, organisation: organisation, project: project, ticket: nil,
                            creator: user, duration: 45, description: 'Eine Buchung')
    end
  end

  let(:transparent) { 'rgba(0, 0, 0, 0)' }

  before do
    ActsAsTenant.current_tenant = organisation
    sign_in user
  end

  # The booking line under its opened group, with transitions off: a style read right
  # after the pointer arrives is then the one that holds.
  def open_the_booking
    visit organisation_time_sessions_path(organisation, project_id_filter: project.id, date_range: 'all')
    wait_for_stimulus('[data-controller="ticket-group"]', 'ticket-group')
    find('[data-controller="ticket-group"]', match: :first).find('button[aria-label]', visible: :all).click
    page.execute_script(<<~JS)
      const still = document.createElement('style')
      still.textContent = '*, *::before, *::after { transition: none !important }'
      document.head.append(still)
    JS
    find("##{dom_id(time_session)}")
  end

  # Whether the row is under the pointer, its background, and how much of the delete
  # button shows (the opacities of the button and every box up to the row, multiplied).
  def state_of(line)
    button = line.find("button[title='#{I18n.t('views.organisations.time_sessions.index_table.delete_tooltip')}']",
                       visible: :all)
    page.evaluate_script(<<~JS, line, button)
      (function(row, button) {
        let shown = 1
        for (let node = button; node !== row.parentElement; node = node.parentElement) {
          shown *= parseFloat(getComputedStyle(node).opacity)
        }
        return { hovered: row.matches(':hover'), background: getComputedStyle(row).backgroundColor, shown: shown }
      })(arguments[0], arguments[1])
    JS
  end

  def media
    page.evaluate_script("['(hover: hover)', '(pointer: fine)'].map(q => matchMedia(q).matches)")
  end

  context 'with a finger' do
    before { driven_by :selenium_chrome_headless_touch }

    it 'shows the actions of a booking without a hover' do
      line = open_the_booking
      expect(media).to eq([false, false])

      expect(state_of(line)['shown']).to eq(1)
    end

    it 'keeps no hover tint on a row it tapped, in Tailwind and in a stylesheet' do
      line = open_the_booking
      line.hover
      expect(state_of(line)).to include('hovered' => true, 'background' => transparent)

      sidebar_row = find('.sidebar-row:not(.sidebar-row--active)', match: :first)
      at_rest = sidebar_row.evaluate_script('getComputedStyle(this).backgroundColor')
      sidebar_row.hover
      expect(sidebar_row.evaluate_script("[this.matches(':hover'), getComputedStyle(this).backgroundColor]"))
        .to eq([true, at_rest])
    end
  end

  context 'with a mouse' do
    before { driven_by :selenium_chrome_headless_full }

    it 'hides the actions until the pointer is on the row, and tints the row and the sidebar under it' do
      line = open_the_booking
      expect(media).to eq([true, true])
      expect(state_of(line)['shown']).to eq(0)

      line.hover
      state = state_of(line)
      expect(state).to include('hovered' => true, 'shown' => 1)
      expect(state['background']).not_to eq(transparent)

      sidebar_row = find('.sidebar-row:not(.sidebar-row--active)', match: :first)
      at_rest = sidebar_row.evaluate_script('getComputedStyle(this).backgroundColor')
      sidebar_row.hover
      expect(sidebar_row.evaluate_script('getComputedStyle(this).backgroundColor')).not_to eq(at_rest)
    end
  end
end
