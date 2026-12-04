# frozen_string_literal: true

require 'rails_helper'

# The search field on top of the sidebar opens a body-level overlay; the close button,
# Escape, and the Cmd/Ctrl+K shortcut all drive it via search_overlay_controller.
#
# NOTE: the default system driver disables CSS, so we assert on the `hidden` class
# (toggled by the controller) instead of Capybara visibility — same approach as
# time_sessions_modal_spec.
RSpec.describe 'Global search overlay', type: :system do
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

  before do
    ActsAsTenant.current_tenant = organisation
    sign_in user
    # Search lives in the app sidebar; Appearance has the management sidebar.
    visit organisation_root_path(organisation)
    # The first example of a run meets a cold browser: a click before the controller
    # connected does nothing (spec/support/stimulus_helpers.rb).
    wait_for_stimulus('body', 'search-overlay')
  end

  def overlay
    page.find('[data-search-overlay-target="overlay"]', visible: :all)
  end

  it 'starts closed and opens when clicking the "Suche" nav item' do
    expect(overlay[:class]).to include('hidden')
    find('[data-action="search-overlay#open"]').click
    expect(overlay[:class]).not_to include('hidden')
  end

  it 'closes the overlay via the close button' do
    find('[data-action="search-overlay#open"]').click
    expect(overlay[:class]).not_to include('hidden')
    find('[data-action="click->search-overlay#close"]').click
    expect(overlay[:class]).to include('hidden')
  end

  it 'closes the overlay on Escape' do
    find('[data-action="search-overlay#open"]').click
    expect(overlay[:class]).not_to include('hidden')
    find('body').send_keys(:escape)
    expect(overlay[:class]).to include('hidden')
  end

  it 'closes the overlay when the backdrop (not the panel) is clicked' do
    find('[data-action="search-overlay#open"]').click
    expect(overlay[:class]).not_to include('hidden')

    # Click inside the panel -> closeOnBackdrop must NOT close (panel containment guard).
    page.execute_script(%{document.querySelector('[data-search-overlay-target="panel"]').click()})
    expect(overlay[:class]).not_to include('hidden')

    # Click the overlay backdrop (container outside the panel) -> closes.
    page.execute_script(%{document.querySelector('[data-search-overlay-target="overlay"]').click()})
    expect(overlay[:class]).to include('hidden')
  end

  it 'toggles the overlay open and shut via the Cmd/Ctrl+K shortcut' do
    # Find the trigger first so the controller is connected (the keydown listener is
    # attached in connect()) before we dispatch the synthetic event — avoids a flake
    # where the event fires before mount.
    find('[data-action="search-overlay#open"]')
    expect(overlay[:class]).to include('hidden')

    cmd_k = %{document.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', metaKey: true }))}
    page.execute_script(cmd_k)
    expect(overlay[:class]).not_to include('hidden')

    page.execute_script(cmd_k) # press again -> toggle shut
    expect(overlay[:class]).to include('hidden')
  end

  # The search field on top of the sidebar is the layer's door: a button, so Enter on it
  # opens the layer, and Escape gives the focus back to it (keyboard users).
  it 'opens from the focused field with Enter and gives the focus back to the field on Escape' do
    field = find('#global-search-nav button[data-action="search-overlay#open"]')
    page.execute_script("document.querySelector('#global-search-nav button').focus()")
    field.send_keys(:enter)
    expect(overlay[:class]).not_to include('hidden')

    page.send_keys(:escape)
    expect(overlay[:class]).to include('hidden')
    expect(page.evaluate_script("document.activeElement === document.querySelector('#global-search-nav button')")).to be true
  end

  it 'still holds the project choice and the text input in the layer opened from the field' do
    find('#global-search-nav button[data-action="search-overlay#open"]').click
    expect(overlay[:class]).not_to include('hidden')

    expect(overlay).to have_css('select[name="project_id"]', visible: :all)
    expect(overlay).to have_css('input[type="text"][name="power_search_query"]', visible: :all)
    expect(page.evaluate_script('document.activeElement && document.activeElement.name')).to eq('power_search_query')
  end
end
