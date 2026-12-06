# frozen_string_literal: true

require 'rails_helper'

# End-to-end JS wiring for the participant SlimSelect field — the layer the model /
# actor / request / node:test specs can't reach: the Stimulus controller connects,
# SlimSelect initializes on the native <select multiple>, the importmap bare
# specifiers (slim-select + meetings/participant_parser + name_normalizer) actually
# resolve in a real browser, and the Option-C mirror wires the current selection
# into the indexed hidden inputs so a save persists user_id vs. external correctly.
#
# Reworked from the Slice 1b chip combobox: names are now selected directly (no
# confirm step — plan decision 1), members link via a "user:<uuid>" option value,
# external names are added via SlimSelect `addable`, and the offline transcript
# parser feeds the same field on paste. The "removed everyone → cleared" sentinel
# path is proven at the (reliable, non-browser) actor level instead.
#
# SlimSelect 2.9.2 note: the dropdown content (.ss-content > .ss-list > .ss-option,
# the search input, the .ss-addable button) is appended to document.body, so those
# are matched globally; the tokens (.ss-value / .ss-value-text) live in .ss-main.
RSpec.describe 'Meeting participant field (SlimSelect)', type: :system do
  before { Prosopite.pause }
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation,
                          role: create(:admin_role, organisation: organisation), active: true)
    end
  end
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  # A second project member so the member link (user_id) is unambiguous vs. the
  # signed-in creator.
  let(:member) do
    u = create(:user, first_name: 'Mara', last_name: 'Meier')
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: u, organisation: organisation,
                          role: create(:role, title: "Role #{SecureRandom.hex(4)}", organisation: organisation), active: true)
      create(:project_permission, user: u, project: project, meetings_access: 'read_write')
    end
    u
  end

  before do
    ActsAsTenant.current_tenant = organisation
    sign_in user
  end

  def open_participant_select
    find('#meeting-participants-select', visible: :all).sibling('.ss-main').click
  end

  it 'links a member, adds an external name, adopts parsed names, and saves each correctly' do
    member_name = member.display_name

    visit organisation_project_meetings_path(organisation, project)
    click_on I18n.t('views.organisations.meetings.index.new_meeting')

    expect(page).to have_field('Titel')
    fill_in 'Titel', with: 'Kickoff Call'

    # 1) Pick a project member from the dropdown → linked (user_id) token.
    #    (have_selector waits — SlimSelect debounces its afterChange.)
    open_participant_select
    find('.ss-option', text: member_name).click
    expect(page).to have_selector('.ss-main .ss-value-text', text: member_name)

    # 2) Add an external free-text name via `addable` (dropdown stays open —
    #    closeOnSelect is false — so the search box is still present). Enter on the
    #    search input triggers the addable (SlimSelect 2.9.2 keydown handler).
    search = find('.ss-search input')
    search.set('Extern Otto')
    search.send_keys(:enter)
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Extern Otto')

    # 3) Paste a transcript → the offline parser selects the speaker names directly
    #    (no confirm step). Proves the bare-specifier imports resolve in the browser.
    page.execute_script(<<~JS)
      const ta = document.querySelector('[data-meeting-participants-target="transcript"]');
      ta.value = '**Karl Krause:** Guten Morgen.\\n**Bert Bauer:** Moin zusammen.';
      ta.dispatchEvent(new Event('paste'));
    JS
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Karl Krause')
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Bert Bauer')

    click_on I18n.t('views.organisations.meetings.form.save')
    expect(page).to have_css('h2', text: 'Kickoff Call')

    meeting = ActsAsTenant.with_tenant(organisation) { Meeting.find_by(title: 'Kickoff Call') }
    participants = meeting.meeting_participants.index_by(&:display_name)

    # Member is linked; the free-text and parsed names are external (no user_id).
    expect(participants.keys).to contain_exactly(member_name, 'Extern Otto', 'Karl Krause', 'Bert Bauer')
    expect(participants[member_name].user_id).to eq(member.id)
    expect(participants['Extern Otto'].user_id).to be_nil
    expect(participants['Karl Krause'].user_id).to be_nil
  end

  # A contact of the people directory is offered with its company and saved
  # linked (person_id). The transcript parser does not add the same name again
  # as a free name beside it: that guess would take the picked contact's place.
  it 'links a contact of the people directory picked in the field' do
    contact = create(:person, organisation: organisation, name: 'Jonas Weber', company: 'Hostwerk GmbH')

    visit organisation_project_meetings_path(organisation, project)
    click_on I18n.t('views.organisations.meetings.index.new_meeting')
    fill_in 'Titel', with: 'Hosting-Abstimmung'

    open_participant_select
    find('.ss-option', text: 'Hostwerk GmbH').click
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Jonas Weber')

    page.execute_script(<<~JS)
      const ta = document.querySelector('[data-meeting-participants-target="transcript"]');
      ta.value = '**Jonas Weber:** Guten Morgen.\\n**Bert Bauer:** Moin zusammen.';
      ta.dispatchEvent(new Event('paste'));
    JS
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Bert Bauer')
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Jonas Weber', count: 1)

    click_on I18n.t('views.organisations.meetings.form.save')
    expect(page).to have_css('h2', text: 'Hosting-Abstimmung')

    meeting = ActsAsTenant.with_tenant(organisation) { Meeting.find_by(title: 'Hosting-Abstimmung') }
    rows = meeting.meeting_participants.to_a
    expect(rows.map { |row| [row.display_name, row.person_id] })
      .to contain_exactly(['Jonas Weber', contact.id], ['Bert Bauer', nil])
  end

  def paste_transcript(text)
    page.execute_script(<<~JS, text)
      const ta = document.querySelector('[data-meeting-participants-target="transcript"]');
      ta.value = arguments[0];
      ta.dispatchEvent(new Event('paste'));
    JS
  end

  def saved_participants(title)
    meeting = ActsAsTenant.with_tenant(organisation) { Meeting.find_by(title: title) }
    meeting.meeting_participants.map { |row| [row.display_name, row.person_id] }
  end

  # A name is no proof of a person: a transcript that names a contact adds the
  # free name, and the contact stays offered, unpicked.
  it 'never links a contact the transcript names but nobody picked' do
    create(:person, organisation: organisation, name: 'Jonas Weber', company: 'Hostwerk GmbH')

    visit organisation_project_meetings_path(organisation, project)
    click_on I18n.t('views.organisations.meetings.index.new_meeting')
    fill_in 'Titel', with: 'Hosting-Abstimmung'

    paste_transcript("**Jonas Weber:** Guten Morgen.\n**Bert Bauer:** Moin zusammen.")
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Bert Bauer')
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Jonas Weber', count: 1)
    open_participant_select
    expect(page).to have_selector('.ss-option', text: 'Hostwerk GmbH')

    click_on I18n.t('views.organisations.meetings.form.save')
    expect(page).to have_css('h2', text: 'Hosting-Abstimmung')
    expect(saved_participants('Hosting-Abstimmung')).to contain_exactly(['Jonas Weber', nil], ['Bert Bauer', nil])
  end

  # The free name came from a guess; the pick is the writer's. Two chips of one
  # name would be refused on save, and the unsaved selection lost.
  it 'replaces a free name with the contact of that name picked after it' do
    contact = create(:person, organisation: organisation, name: 'Jonas Weber', company: 'Hostwerk GmbH')

    visit organisation_project_meetings_path(organisation, project)
    click_on I18n.t('views.organisations.meetings.index.new_meeting')
    fill_in 'Titel', with: 'Hosting-Abstimmung'

    paste_transcript("**Jonas Weber:** Guten Morgen.\n**Bert Bauer:** Moin zusammen.")
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Jonas Weber', count: 1)

    open_participant_select
    find('.ss-option', text: 'Hostwerk GmbH').click
    # What the form posts: the pick is mirrored (its person_id), and the name once.
    expect(page).to have_css("input[name$='[person_id]'][value='#{contact.id}']", visible: :hidden)
    expect(page).to have_css("input[name$='[display_name]'][value='Jonas Weber']", visible: :hidden, count: 1)
    expect(page).to have_selector('.ss-main .ss-value-text', text: 'Jonas Weber', count: 1)

    click_on I18n.t('views.organisations.meetings.form.save')
    expect(page).to have_css('h2', text: 'Hosting-Abstimmung')
    expect(saved_participants('Hosting-Abstimmung'))
      .to contain_exactly(['Jonas Weber', contact.id], ['Bert Bauer', nil])
  end

  # A meeting holds no two participants of one name, so the second pick of a
  # name takes the first one's place instead of a save that is refused.
  it 'keeps the later of two contacts of one name' do
    create(:person, organisation: organisation, name: 'Jonas Weber', company: 'Hostwerk GmbH')
    later = create(:person, organisation: organisation, name: 'Jonas Weber', company: 'Andere AG')

    visit organisation_project_meetings_path(organisation, project)
    click_on I18n.t('views.organisations.meetings.index.new_meeting')
    fill_in 'Titel', with: 'Hosting-Abstimmung'

    open_participant_select
    find('.ss-option', text: 'Hostwerk GmbH').click
    expect(page).to have_css("input[name$='[display_name]'][value='Jonas Weber']", visible: :hidden, count: 1)
    find('.ss-option', text: 'Andere AG').click
    expect(page).to have_css("input[name$='[person_id]'][value='#{later.id}']", visible: :hidden)
    expect(page).to have_css("input[name$='[display_name]'][value='Jonas Weber']", visible: :hidden, count: 1)

    click_on I18n.t('views.organisations.meetings.form.save')
    expect(page).to have_css('h2', text: 'Hosting-Abstimmung')
    expect(saved_participants('Hosting-Abstimmung')).to eq([['Jonas Weber', later.id]])
  end

  # A member's option bears the member's current name, the row of a contact the
  # name the meeting gave it. After a rename in the profile both can be one name
  # on the page as drawn. Nobody picked either, so the form drops neither: the
  # save is refused as before, and no participant goes without a word.
  it 'drops no participant of the page as drawn when a member was renamed to the name of another' do
    contact = create(:person, organisation: organisation, name: member.display_name, company: 'Hostwerk GmbH')
    meeting = ActsAsTenant.with_tenant(organisation) do
      m = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      create(:meeting_participant, meeting: m, display_name: 'Mara Alt', user: member)
      create(:meeting_participant, meeting: m, display_name: member.display_name, person: contact)
      m
    end

    visit organisation_project_meeting_path(organisation, project, meeting)
    within('#meeting_display_frame') do
      find("a[title='#{I18n.t('views.organisations.meetings.show.edit_meeting')}']", match: :first).click
    end
    expect(page).to have_field('Titel', with: 'Retro')
    expect(page).to have_css("input[name$='[user_id]'][value='#{member.id}']", visible: :hidden)
    expect(page).to have_css("input[name$='[person_id]'][value='#{contact.id}']", visible: :hidden)
    fill_in 'Titel', with: 'Retro 2'
    click_on I18n.t('views.organisations.meetings.form.save')

    expect(page).to have_text(I18n.t('activerecord.errors.models.meeting.duplicate_participant_name'))
    rows = ActsAsTenant.with_tenant(organisation) { meeting.reload.meeting_participants.to_a }
    expect(rows.map { |row| [row.display_name, row.user_id, row.person_id] })
      .to contain_exactly(['Mara Alt', member.id, nil], [member.display_name, nil, contact.id])
  end

  # Enter in the search adds the typed text as a free name, whatever is
  # highlighted. A free name of a member already picked looks like the member's
  # chip; taking its place would save the member as a plain name.
  it 'keeps a picked member when the same name is typed as a free name' do
    member_name = member.display_name

    visit organisation_project_meetings_path(organisation, project)
    click_on I18n.t('views.organisations.meetings.index.new_meeting')
    fill_in 'Titel', with: 'Kickoff Call'

    open_participant_select
    find('.ss-option', text: member_name).click
    expect(page).to have_css("input[name$='[user_id]'][value='#{member.id}']", visible: :hidden)

    search = find('.ss-search input')
    search.set(member_name)
    search.send_keys(:enter)
    # The free option exists once Enter was handled; the submit then saves the
    # selection as savedSelection settles it, whatever the debounce has done.
    expect(page).to have_css("#meeting-participants-select option[value='#{member_name}']", visible: :all)

    click_on I18n.t('views.organisations.meetings.form.save')
    expect(page).to have_css('h2', text: 'Kickoff Call')
    meeting = ActsAsTenant.with_tenant(organisation) { Meeting.find_by(title: 'Kickoff Call') }
    expect(meeting.meeting_participants.map { |row| [row.display_name, row.user_id] })
      .to eq([[member_name, member.id]])
  end

  # Two options of one name drawn on the page are a clash nobody made here. A
  # pick of that name does not settle it by dropping both: the save refuses the
  # clash, and neither participant goes.
  it 'drops neither of two drawn options of one name when a third of that name is picked' do
    contact = create(:person, organisation: organisation, name: member.display_name, company: 'Hostwerk GmbH')
    meeting = ActsAsTenant.with_tenant(organisation) do
      m = create(:meeting, organisation: organisation, project: project, title: 'Retro')
      create(:meeting_participant, meeting: m, display_name: 'Mara Alt', user: member)
      create(:meeting_participant, meeting: m, display_name: member.display_name)
      m
    end

    visit organisation_project_meeting_path(organisation, project, meeting)
    within('#meeting_display_frame') do
      find("a[title='#{I18n.t('views.organisations.meetings.show.edit_meeting')}']", match: :first).click
    end
    expect(page).to have_field('Titel', with: 'Retro')
    expect(page).to have_css("input[name$='[user_id]'][value='#{member.id}']", visible: :hidden)

    open_participant_select
    find('.ss-option', text: 'Hostwerk GmbH').click
    expect(page).to have_css("input[name$='[person_id]'][value='#{contact.id}']", visible: :hidden)
    expect(page).to have_css("input[name$='[user_id]'][value='#{member.id}']", visible: :hidden)
    fill_in 'Titel', with: 'Retro 2'
    click_on I18n.t('views.organisations.meetings.form.save')

    expect(page).to have_text(I18n.t('activerecord.errors.models.meeting.duplicate_participant_name'))
    rows = ActsAsTenant.with_tenant(organisation) { meeting.reload.meeting_participants.to_a }
    expect(rows.map { |row| [row.display_name, row.user_id, row.person_id] })
      .to contain_exactly(['Mara Alt', member.id, nil], [member.display_name, nil, nil])
  end
end
