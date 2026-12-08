# frozen_string_literal: true

require 'rails_helper'

# What: the page title (h1) stands at the same place on every list page:
#       the same distance from the left edge and from the top of the main
#       column as on "Alle Meetings". The list below starts at the same left
#       edge as the title.
# Why:  until 2026-11-10 the pages built on the people head (Personen, Inbox,
#       Glossar) indented head, tools and list by another 24 px and the head
#       by 20 px from the top, on top of the main column's own padding: their
#       title stood 24 px further right and 20 px lower than everywhere else.
#       Measured in a browser, because the offset is a sum of paddings in
#       several places that no single file shows.
RSpec.describe 'Page title edge', type: :system do
  before { Prosopite.pause }
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:role) { create(:admin_role, organisation: organisation) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      create(:person, organisation: organisation)
    end
    login_as(user, scope: :user)
    page.driver.browser.manage.window.resize_to(1400, 800)
  end

  # Title and first list edge relative to <main>, in whole pixels.
  def edges(path, list_selector)
    visit path
    expect(page).to have_css('main h1')
    page.evaluate_script(<<~JS)
      (function () {
        var main = document.querySelector('main').getBoundingClientRect();
        var title = document.querySelector('main h1').getBoundingClientRect();
        var list = document.querySelector(#{list_selector.to_json});
        return { title_left: Math.round(title.left - main.left),
                 title_top: Math.round(title.top - main.top),
                 list_left: list && Math.round(list.getBoundingClientRect().left - main.left) };
      })()
    JS
  end

  # A redirect must not keep a measurement green: the title stands at the same place
  # on the page a redirect lands on. So the visit has to have landed on the page it
  # names, by its address and by the name the page gives itself: the crumb's page
  # below a section, the open tab on a tab page.
  def expect_landed_on(path, crumb_page: nil, open_tab: nil)
    expect(page).to have_current_path(path)
    expect(page).to have_css('main [data-section-crumb] [aria-current="page"]', exact_text: crumb_page) if crumb_page
    expect(page).to have_css('main nav:not([data-section-crumb]) [aria-current="page"]', exact_text: open_tab) if open_tab
  end

  it 'puts the title of Personen, Mitteilungen and Glossar where "Alle Meetings" puts it' do
    reference = edges(organisation_meetings_path(organisation), 'main h1')

    {
      'Personen' => [organisation_people_path(organisation), '.people-tools > :first-child'],
      'Mitteilungen' => [organisation_notifications_path(organisation, state_filters: %w[read unread]), '.people-list'],
      'Glossar' => [organisation_glossary_terms_path(organisation), '.people-tools > :first-child']
    }.each do |name, (path, list_selector)|
      measured = edges(path, list_selector)

      expect([measured['title_left'], measured['title_top']])
        .to eq([reference['title_left'], reference['title_top']]), "title of #{name}: #{measured.inspect}"
      expect(measured['list_left']).to eq(measured['title_left']), "#{list_selector} of #{name}: #{measured.inspect}"
    end
  end

  # The management area has its own list in the sidebar since 2026-11-11 (the
  # user's condition: the headings stand top and left where they stand
  # everywhere). The sidebar keeps its width, so the title keeps its place.
  it 'puts the title of the management sections where "Alle Meetings" puts it, beside their own sidebar' do
    reference = edges(organisation_meetings_path(organisation), 'main h1')

    {
      'Allgemein' => organisation_settings_path(organisation),
      'Mitglieder' => organisation_memberships_path(organisation),
      'Zugriffsübersicht' => organisation_access_matrix_index_path(organisation)
    }.each do |name, path|
      measured = edges(path, 'main h1')

      expect(page).to have_css('#sidebar [data-management-nav]')
      expect([measured['title_left'], measured['title_top']])
        .to eq([reference['title_left'], reference['title_top']]), "title of #{name}: #{measured.inspect}"
    end
  end

  # The other sections. Import shows only where it is switched on for the organisation.
  it 'puts the title of Rollen und Rechte, its matrix, Archiv, Tags, Darstellung and Import where "Alle Meetings" puts it' do
    organisation.update!(data_import_enabled: true)
    reference = edges(organisation_meetings_path(organisation), 'main h1')

    {
      'Rollen und Rechte' => organisation_roles_path(organisation),
      'Rechte-Matrix' => organisation_roles_path(organisation, view: 'matrix'),
      'Archiv' => organisation_archives_path(organisation),
      'Tags' => organisation_tags_path(organisation),
      'Darstellung' => organisation_appearance_path(organisation),
      'Import' => organisation_codebase_import_files_path(organisation)
    }.each do |name, path|
      measured = edges(path, 'main h1')

      expect(page).to have_css('#sidebar [data-management-nav]')
      expect([measured['title_left'], measured['title_top']])
        .to eq([reference['title_left'], reference['title_top']]), "title of #{name}: #{measured.inspect}"
    end
  end

  # A file uploaded to the organisation's import by the user.
  def import_file(*traits, **attributes)
    ActsAsTenant.with_tenant(organisation) do
      create(:codebase_import_file, *traits, organisation: organisation, user: user, **attributes)
    end
  end

  # A page below a section keeps the section's head and adds the crumb line
  # under it: its title stands where the section's stands, and the crumb starts
  # on the title's left edge. Measured at the crumb's link, the first thing the
  # line shows: a padding inside the line moves the text, not the line's box.
  # Every page below a section: the two role forms, the invitation form, the two
  # forms of a tag and the eight pages of the import, each with the file it needs
  # (spec/requests/organisations/management_pages_below_spec.rb), and with the name
  # its crumb gives it: an import preview of an unfit file lands on the file's page,
  # which has a crumb at the same place.
  it 'puts the title of the pages below a section where "Alle Meetings" puts it, and their crumb on its left edge' do
    organisation.update!(data_import_enabled: true)
    team = ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Team') }
    tag = ActsAsTenant.with_tenant(organisation) { create(:tag, organisation: organisation, name: 'kunde-a') }
    ActsAsTenant.with_tenant(organisation) { create(:tag, organisation: organisation, name: 'kunde a') }
    tickets = import_file(:with_valid_tickets_xml, original_filename: 'beispiel_tickets.xml')
    users = import_file(:with_valid_users_xml, original_filename: 'beispiel_users.xml')
    times = import_file(:with_valid_time_tracking_xml, original_filename: 'beispiel_zeiten.xml')
    processed_in_project = import_file(:with_valid_tickets_xml, :processed, original_filename: 'beispiel_tickets.xml', project: project)
    processed = import_file(:with_valid_tickets_xml, :processed, original_filename: 'beispiel_tickets.xml')
    ActsAsTenant.with_tenant(organisation) do
      create(:ticket, project: project, organisation: organisation)
      create(:imported_object, organisation: organisation, metadata: { 'import_file_id' => processed.id })
    end
    reference = edges(organisation_meetings_path(organisation), 'main h1')
    import_title = ->(key) { I18n.t("views.organisations.codebase_import_files.#{key}") }

    {
      'Neue Rolle' => [new_organisation_role_path(organisation), I18n.t('organisations.roles.new.title')],
      'Rolle bearbeiten' => [edit_organisation_role_path(organisation, team), 'Team'],
      'Mitglied einladen' => [new_organisation_invitation_path(organisation), I18n.t('organisations.invitations.new.title')],
      'Tag umbenennen' => [edit_organisation_tag_path(organisation, tag), I18n.t('views.organisations.tags.edit.title', name: 'kunde-a')],
      'Tag zusammenführen' => [new_merge_organisation_tag_path(organisation, tag),
                               I18n.t('views.organisations.tags.new_merge.title', name: 'kunde-a')],
      'CodebaseHQ Datei hochladen' => [new_organisation_codebase_import_file_path(organisation), import_title.call('new.title')],
      'Importdatei' => [organisation_codebase_import_file_path(organisation, tickets), 'beispiel_tickets.xml'],
      'User-Import Vorschau' => [preview_import_organisation_codebase_import_file_path(organisation, users), import_title.call('preview_import.title')],
      'Ticket-Import Preview' => [preview_tickets_organisation_codebase_import_file_path(organisation, tickets), import_title.call('preview_tickets.title')],
      'Projekt für Zeit-Einträge-Import auswählen' => [select_project_organisation_codebase_import_file_path(organisation, times),
                                                       import_title.call('select_project.title_time')],
      'Zeit-Einträge Import Preview' => [preview_time_sessions_organisation_codebase_import_file_path(organisation, times, project_id: project.id),
                                         import_title.call('preview_time_sessions.title')],
      'Uploads zuordnen' => [assign_uploads_organisation_codebase_import_file_path(organisation, processed_in_project, project_id: project.id),
                             import_title.call('assign_uploads.title')],
      'Import Rollback bestätigen' => [rollback_organisation_codebase_import_file_path(organisation, processed), import_title.call('rollback.title')]
    }.each do |name, (path, crumb_page)|
      measured = edges(path, 'main [data-section-crumb] a')

      expect_landed_on(path, crumb_page: crumb_page)
      expect(page).to have_css('#sidebar [data-management-nav]')
      expect([measured['title_left'], measured['title_top']])
        .to eq([reference['title_left'], reference['title_top']]), "title of #{name}: #{measured.inspect}"
      expect(measured['list_left']).to eq(measured['title_left']), "crumb of #{name}: #{measured.inspect}"
    end
  end

  # The KI section (S3) has a tab row of its own, and the pages below a tab keep
  # it, the tab marked as their parent, with the crumb under it. The title stands
  # where every section puts its own, on a tab page and on a page below a tab, and
  # the crumb starts on the title's left edge.
  it 'puts the title of KI where "Alle Meetings" puts it, on a tab and below one, and the crumb there on its left edge' do
    reference = edges(organisation_meetings_path(organisation), 'main h1')
    ai_t = ->(key) { I18n.t("views.organisations.ai_overview.#{key}") }

    {
      'KI Übersicht' => [organisation_ai_overview_path(organisation), ai_t.call('pages.overview')],
      'Verbrauch' => [organisation_ai_usage_path(organisation), ai_t.call('usage.title')]
    }.each do |name, (path, tab)|
      measured = edges(path, 'main h1')

      expect_landed_on(path, open_tab: tab)
      expect(page).to have_css('#sidebar [data-management-nav]')
      expect([measured['title_left'], measured['title_top']])
        .to eq([reference['title_left'], reference['title_top']]), "title of #{name}: #{measured.inspect}"
    end

    path = new_organisation_prompt_persona_path(organisation)
    measured = edges(path, 'main [data-section-crumb] a')

    expect_landed_on(path, crumb_page: I18n.t('views.organisations.prompt_personas.new.title'))
    expect(page).to have_css('#sidebar [data-management-nav]')
    expect([measured['title_left'], measured['title_top']])
      .to eq([reference['title_left'], reference['title_top']]), "title of Neue Persona: #{measured.inspect}"
    expect(measured['list_left']).to eq(measured['title_left']), "crumb of Neue Persona: #{measured.inspect}"
  end

  # The distance from the crumb line down to the element under it, in whole pixels.
  def distance_under_crumb
    page.evaluate_script(<<~JS)
      (function () {
        var crumb = document.querySelector('main [data-section-crumb]');
        var next = crumb.nextElementSibling;
        while (next && !next.getClientRects().length) { next = next.nextElementSibling; }
        return next && Math.round(next.getBoundingClientRect().top - crumb.getBoundingClientRect().bottom);
      })()
    JS
  end

  # The content keeps the distance under the crumb that it has under a head
  # without one (organisations/shared/_section_crumb): 24 px under the title
  # box, 14 px under a tab bar. On the upload form, the invitation form and the
  # form of a tag the crumb alone holds it; on the role form the form's own mt-6
  # would hold the 24 px even without the crumb's margin.
  it 'keeps the content 24 px under the crumb, and 14 px where a tab bar stands above the crumb' do
    organisation.update!(data_import_enabled: true)
    tag = ActsAsTenant.with_tenant(organisation) { create(:tag, organisation: organisation, name: 'kunde-a') }

    {
      'Neue Rolle' => [new_organisation_role_path(organisation), 24],
      'CodebaseHQ Datei hochladen' => [new_organisation_codebase_import_file_path(organisation), 24],
      'Tag umbenennen' => [edit_organisation_tag_path(organisation, tag), 24],
      'Mitglied einladen' => [new_organisation_invitation_path(organisation), 14]
    }.each do |name, (path, distance)|
      visit path
      expect(page).to have_css('main [data-section-crumb]')
      measured = distance_under_crumb

      expect(measured).to eq(distance), "distance under the crumb of #{name}: #{measured.inspect} px, not #{distance}"
    end
  end

  # Nachrichten stands on a bar of its two views ("Alle", "Archiviert"), as
  # Personen, Glossar and the inbox do: the bar right under the title box, and the
  # bar's divider is the line above the rows. Until 2026-12-04 the head dropped its
  # margin with no bar under it, and the list's ink line sat right under the
  # organisation's name; with the bar the list's own ink line would double the divider.
  it 'puts the bar of Nachrichten right under its title box, and its divider above the rows', :conversations_on do
    other = create(:user)
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: other, organisation: organisation, role: role, active: true)
      result = Actors::StartConversation.call(organisation: organisation, current_user: user,
                                              params: { title: 'Abstimmung', body: 'Hallo', recipient_ids: [other.id] })
      raise result.errors.to_s unless result.success?
    end

    visit organisation_conversations_path(organisation)
    expect(page).to have_css('.conversations-page .list-tab-bar [data-conversation-list-tab]', count: 2)
    expect(page).to have_css('.conversations-page .people-list')
    measured = page.evaluate_script(<<~JS)
      (function () {
        var box = document.querySelector('.conversations-page .people-head > :first-child').getBoundingClientRect();
        var bar = document.querySelector('.conversations-page .list-tab-bar').getBoundingClientRect();
        var list = document.querySelector('.conversations-page .people-list');
        return { bar: Math.round(bar.top - box.bottom), list: Math.round(list.getBoundingClientRect().top - bar.bottom),
                 line: getComputedStyle(list).borderTopWidth };
      })()
    JS

    expect(measured).to eq('bar' => 0, 'list' => 0, 'line' => '0px'), "Nachrichten under its title box: #{measured.inspect}"
  end

  # A file name may have no break point at all, and the crumb shows it twice:
  # as the way back on the pages below a file, as the page on the file's own
  # page. Until 2026-11-11 the way back widened the page on a phone
  # (scrollWidth 508 at 500 px on the ticket preview). The screen is the root's
  # clientWidth, not window.innerWidth: in the phone emulation innerWidth grows
  # with a page that is too wide (509 for 509). The name ends at main's content
  # edge, its right minus its padding: main's own edge would let a name reach
  # into that padding and stay green.
  it 'breaks a long file name in the crumb on a phone instead of widening the page' do
    organisation.update!(data_import_enabled: true)
    file_name = 'codebase_export_beispielprojekt_tickets_vollstaendig_2026_11_11.xml'
    file = import_file(:with_valid_tickets_xml, original_filename: file_name)
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844, deviceScaleFactor: 1, mobile: true)

    {
      'the way back on the ticket preview' => [preview_tickets_organisation_codebase_import_file_path(organisation, file), 'a'],
      'the page on the file page' => [organisation_codebase_import_file_path(organisation, file), '[aria-current="page"]']
    }.each do |place, (path, selector)|
      name_selector = "main [data-section-crumb] #{selector}"
      visit path
      expect(page).to have_css(name_selector, text: file_name)
      measured = page.evaluate_script(<<~JS)
        (function () {
          var name = document.querySelector(#{name_selector.to_json}).getBoundingClientRect();
          var main = document.querySelector('main');
          var content_right = main.getBoundingClientRect().right - parseFloat(getComputedStyle(main).paddingRight);
          return { page_width: document.documentElement.scrollWidth, screen_width: document.documentElement.clientWidth,
                   name_right: Math.round(name.right), content_right: Math.round(content_right) };
        })()
      JS

      expect(measured['page_width']).to be <= measured['screen_width'], "#{place}: the page is wider than the phone: #{measured.inspect}"
      expect(measured['name_right']).to be <= measured['content_right'], "#{place}: the name reaches into main's padding: #{measured.inspect}"
    end
  ensure
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
  end

  # The way back wraps on a phone when it is a long file name (the pages below a
  # file). "‹" before it and "/" after it stand on its first line: until
  # 2026-11-11 both were centred on the whole name and stood between its lines.
  # Measured on the glyphs: the text box of "‹" and of "/" against the box of the
  # name's first line, top and bottom, which share one baseline and one font size.
  it 'keeps "‹" and "/" on the first line of a way back that wraps on a phone' do
    organisation.update!(data_import_enabled: true)
    file = import_file(:with_valid_tickets_xml, original_filename: 'codebase_export_beispielprojekt_tickets_vollstaendig_2026_11_11.xml')
    path = preview_tickets_organisation_codebase_import_file_path(organisation, file)
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844, deviceScaleFactor: 1, mobile: true)

    visit path
    expect_landed_on(path, crumb_page: I18n.t('views.organisations.codebase_import_files.preview_tickets.title'))
    measured = page.evaluate_script(<<~JS)
      (function () {
        var crumb = document.querySelector('main [data-section-crumb]');
        var link = crumb.querySelector('a');
        var glyphs = function (node) { var range = document.createRange(); range.selectNodeContents(node); return range.getClientRects(); };
        var name = Array.prototype.find.call(link.childNodes, function (node) { return node.nodeType === 3 && node.textContent.trim(); });
        var lines = glyphs(name);
        var offset = function (element) {
          var box = glyphs(element)[0];
          return [Math.round(box.top - lines[0].top), Math.round(box.bottom - lines[0].bottom)];
        };
        return { lines: lines.length, chevron: offset(link.querySelector('[aria-hidden="true"]')),
                 slash: offset(crumb.querySelector('li > [aria-hidden="true"]')) };
      })()
    JS

    expect(measured['lines']).to be > 1, "the way back does not wrap, so nothing is measured: #{measured.inspect}"
    expect(measured['chevron']).to eq([0, 0]), "‹ against the first line of the name, [top, bottom] in px: #{measured.inspect}"
    expect(measured['slash']).to eq([0, 0]), "/ against the first line of the name, [top, bottom] in px: #{measured.inspect}"
  ensure
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
  end

  # The column heads (user, 2026-11-11): Personen wears the head of "Alle
  # Meetings" (.column-head, F43), in its type and at its distance from the
  # tab row and from the ink line below. Until then it had two plain words of
  # its own, 18 px under the tab row and 2 px above the line.
  def column_head(path, head_row, label)
    visit path
    expect(page).to have_css(label)
    page.evaluate_script(<<~JS)
      (function () {
        var tabs = document.querySelector('[role="tablist"]').getBoundingClientRect();
        var row = document.querySelector(#{head_row.to_json}).getBoundingClientRect();
        var element = document.querySelector(#{label.to_json});
        var walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT,
          { acceptNode: function (n) { return n.textContent.trim() ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP; } });
        var word = walker.nextNode();
        var range = document.createRange(); range.selectNodeContents(word);
        var text = range.getBoundingClientRect();
        var style = getComputedStyle(word.parentElement);
        return { above: Math.round(text.top - tabs.bottom), below: Math.round(row.bottom - text.bottom),
                 type: [style.fontFamily, style.fontSize, style.textTransform, style.letterSpacing] };
      })()
    JS
  end

  it 'puts the column heads of Personen where "Alle Meetings" puts its own, in the same type' do
    ActsAsTenant.with_tenant(organisation) { create(:meeting, organisation: organisation, project: project) }
    reference = column_head(organisation_meetings_path(organisation), 'table.meeting-table thead tr',
                            'table.meeting-table thead th:first-child')
    measured = column_head(organisation_people_path(organisation), '.people-columns', '.people-columns__link')

    expect(measured['type']).to eq(reference['type'])
    expect(measured['above']).to be_within(1).of(reference['above']), "#{measured.inspect} against #{reference.inspect}"
    expect(measured['below']).to be_within(1).of(reference['below']), "#{measured.inspect} against #{reference.inspect}"
  end
end
