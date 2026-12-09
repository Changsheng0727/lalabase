# frozen_string_literal: true

# View helpers for the organisation sidebar navigation (common/_navigation_application).
#
# Two responsibilities, both extracted here so they live in exactly ONE place:
#   1. The permission gates for the org switcher menu and the gear that opens the
#      management area (moved verbatim from the inline checks that used to sit in the
#      partial).
#   2. The SINGLE source of truth for the sections of the management area: the
#      sidebar's management list renders from #management_sections, and the section a
#      page belongs to (#management_section_key) derives from the SAME definition. No
#      mirrored array, so the two can never drift apart.
module NavigationHelper
  # Max number of organisation rows shown directly in the switcher menu. Beyond this
  # the user is sent to the full cockpit via "Alle Organisationen" (kept as a named
  # constant instead of a magic number so the boundary is testable + self-documenting).
  ORG_MENU_LIMIT = 7

  # One entry per section of the management area. `controller_name` is the RAILS
  # controller_name of the section's page (deliberately NOT the key `controller:`, which
  # the stimulus-wiring guard reads as a Stimulus mount); #management_section_key finds
  # the section of a page by it, and the section of a page below one through
  # MANAGEMENT_PAGE_SECTIONS. `label_key` / `path_helper` are resolved lazily in
  # #management_sections because both need view context (I18n + the URL helpers, which
  # take the org).
  #
  # `gate:` names an Organisation predicate that must answer true for the section to be
  # offered at all. It is data rather than an inline `if` in the renderer so a second
  # gated section needs no new branch. The gate hides the ENTRANCE only; the matching
  # policy still has to refuse the actions (CodebaseImportFilePolicy#import_permitted?).
  #
  # Since 2026-11-11 the sections are no tab row any more but the sidebar's own list while
  # the area is open (common/_navigation_management, doc/verwaltung_seitennavigation_plan.md);
  # the constant keeps the name it had as a tab row. `icon:` is the row's sign there,
  # `group:` the block it stands in (a hairline between blocks), in this order: what the
  # organisation is, what it uses, the account above it.
  SETTINGS_TABS = [
    { key: :general,    controller_name: 'organisation_settings', label_key: 'settings.organisation_settings', path_helper: :organisation_settings_path,              icon: 'bi-building',          group: :organisation },
    { key: :members,    controller_name: 'memberships',           label_key: 'settings.members',               path_helper: :organisation_memberships_path,           icon: 'bi-people',            group: :organisation },
    { key: :roles,      controller_name: 'roles',                 label_key: 'settings.roles_permissions',     path_helper: :organisation_roles_path,                 icon: 'bi-shield-check',      group: :organisation },
    { key: :archive,    controller_name: 'archives',              label_key: 'settings.archive',               path_helper: :organisation_archives_path,              icon: 'bi-archive',           group: :organisation },
    { key: :tags,       controller_name: 'tags',                  label_key: 'settings.tags',                  path_helper: :organisation_tags_path,                  icon: 'bi-tags',              group: :organisation },
    { key: :appearance, controller_name: 'appearances',           label_key: 'settings.appearance',            path_helper: :organisation_appearance_path,            icon: 'bi-palette',           group: :organisation },
    { key: :ai,         controller_name: 'ai_overviews',          label_key: 'settings.ai',                    path_helper: :organisation_ai_overview_path,           icon: 'bi-stars',             group: :uses },
    { key: :import,     controller_name: 'codebase_import_files', label_key: 'settings.import_data',           path_helper: :organisation_codebase_import_files_path, icon: 'bi-box-arrow-in-down', group: :uses, gate: :data_import_enabled? },
    # Billing sits LAST on purpose: it is the only section that leaves the organisation
    # and talks about the account above it (BillingController forwards there), which its
    # row says with an outward sign (`leaves:`). Like every other section it is offered to
    # everyone who reaches the management area and gated per page by Pundit
    # (AccountPolicy#show_overview?).
    { key: :billing,    controller_name: 'billing',               label_key: 'settings.billing',               path_helper: :organisation_billing_path,               icon: 'bi-receipt',           group: :account, leaves: true }
  ].each(&:freeze).freeze

  # The controller of each section's page, derived from the list above, never
  # hand-maintained alongside it.
  SETTINGS_TAB_CONTROLLERS = SETTINGS_TABS.map { |tab| tab[:controller_name] }.freeze

  # The times area: the one time list and the billings behind it. Same shape and
  # same reason as SETTINGS_TABS: organisations/shared/_times_subnav renders
  # these, and times_section_active? derives the sidebar "Zeiten" highlight
  # from the same list, so the two cannot drift. `policy:` names the Pundit
  # question a tab has to answer yes to before it is offered: the bar shows no
  # tab that would end in an error message (unlike the management list, which
  # offers its sections to whoever reaches the area and lets each page refuse).
  TIMES_TABS = [
    { key: :times, controller_name: 'time_sessions', label_key: 'navigation.times_tabs.times',
      path_helper: :organisation_time_sessions_path, policy: [TimeSession, :index?] },
    { key: :billings, controller_name: 'time_session_groups', label_key: 'navigation.times_tabs.billings',
      path_helper: :organisation_time_session_groups_path, policy: [TimeSessionGroup, :index?] }
  ].each(&:freeze).freeze

  TIMES_TAB_CONTROLLERS = TIMES_TABS.map { |tab| tab[:controller_name] }.freeze

  # The meetings area of the sidebar: "Meetings" and the glossary. The
  # glossary has no sidebar entry of its own (user, 04.11.2026: it only serves
  # the transcription of meetings); it is reached from the head of the
  # meetings pages, and "Meetings" stays lit while it is open.
  MEETINGS_SECTION_CONTROLLERS = %w[meetings_overview glossary].freeze

  # The controllers of the AI section: the hub (the section's entry in SETTINGS_TABS),
  # the other pages of its tab row (AI_SECTION_TABS) and the own configuration below
  # Zugang. The sidebar lists the section once, so only the hub is in SETTINGS_TABS;
  # this list keeps the other pages in the area (MANAGEMENT_PAGE_SECTIONS maps each to
  # :ai). The trap of doc/ki_bereich_navigation_plan.md §7 still holds: a page missing
  # here leaves the area, the sidebar shows the app's entries on it with no section
  # marked, and spec/architecture/management_head_guard_spec.rb refuses its head.
  AI_AREA_CONTROLLERS = %w[
    ai_overviews ai_settings ai_sync_statuses prompt_personas ai_usages ai_protocols ai_configurations
  ].freeze

  # The tab row of the AI section (doc/verwaltung_seitennavigation_plan.md §2.3, S3): a
  # section with pages of its own gets a tab row, as the times area has one. The hub comes
  # first as "Übersicht", then its pages in the order of its rows. This supersedes N1 of
  # doc/ki_bereich_navigation_plan.md §3.2 (the hub and no second tab row), decided for the
  # AI area alone on 2026-08-01 and replaced by the user on 2026-11-11; the hub stays the
  # first tab.
  #
  # `needs_ai:` marks the pages that only mean something while AI runs. With AI off their
  # tabs stay in the row but locked, as the hub's rows are (§7a, 2): a prospect sees what
  # they would get. Zugang and Protokoll stay open, as on the hub: the access is prepared
  # before switching on, and the protocol keeps the record of a switch-off.
  AI_SECTION_TABS = [
    { key: :overview, label_key: 'views.organisations.ai_overview.pages.overview', path_helper: :organisation_ai_overview_path },
    { key: :access,   label_key: 'views.organisations.ai_overview.pages.access',   path_helper: :organisation_ai_settings_path },
    { key: :usage,    label_key: 'views.organisations.ai_overview.usage.title',    path_helper: :organisation_ai_usage_path, needs_ai: true },
    { key: :index,    label_key: 'views.organisations.ai_overview.pages.index',    path_helper: :organisation_ai_sync_status_path, needs_ai: true },
    { key: :personas, label_key: 'views.organisations.ai_overview.pages.personas', path_helper: :organisation_prompt_personas_path, needs_ai: true },
    { key: :protocol, label_key: 'views.organisations.ai_overview.protocol.title', path_helper: :organisation_ai_protocol_path }
  ].each(&:freeze).freeze

  # Pages below a section that are no section of their own: the section they belong to
  # stays marked in the sidebar while they are open. The access overview, the
  # invitation form and the proposal of a successor in conversations belong to the
  # members; every page of the AI area to "KI".
  MANAGEMENT_PAGE_SECTIONS = {
    'access_matrix' => :members,
    'invitations' => :members,
    'conversation_successions' => :members
  }.merge(AI_AREA_CONTROLLERS.index_with { :ai }).freeze

  # Where the logo in the sidebar leads. Someone in two or more organisations gets the
  # start of the level above them (ApplicationController#level_home_path: the inbox above
  # the organisations, user, 2026-11-14); someone in one stays on that organisation's
  # start page, and outside any organisation it is the root. The count comes from
  # switcher_organisations (ApplicationController, memoised per request): the org
  # switcher in the same sidebar reads the same list, so the logo costs no query of its
  # own there.
  def brand_link_path
    return root_path unless user_signed_in?
    return level_home_path if switcher_organisations(current_user).size >= 2

    current_organisation.present? ? organisation_root_path(organisation_id: current_organisation.id) : root_path
  end

  # Render-ready section list: resolves label + path for `org`, dropping every section
  # whose `gate:` predicate the org answers false to. The sidebar's management list and the
  # phone's "Mehr" page render it; the organisation switch takes the open section's path
  # from it (OrganisationsController#management_section_path).
  def management_sections(org)
    SETTINGS_TABS.filter_map do |tab|
      next if tab[:gate] && !org&.public_send(tab[:gate])

      { key: tab[:key], label: t(tab[:label_key]), path: public_send(tab[:path_helper], org),
        icon: tab[:icon], group: tab[:group], leaves: tab[:leaves] == true }
    end
  end

  # The section the current page belongs to (a SETTINGS_TABS key), nil outside the
  # management area: a section page by its controller, a page below one through
  # MANAGEMENT_PAGE_SECTIONS.
  def management_section_key(name = controller_name)
    NavigationHelper.section_key_for(name)
  end

  # The same answer without a view: Organisations::ManagementReturn asks it in a
  # before_action, where calling `helpers` would build (and keep) a view context before
  # the controller has set its instance variables.
  def self.section_key_for(name)
    SETTINGS_TABS.find { |tab| tab[:controller_name] == name }&.dig(:key) || MANAGEMENT_PAGE_SECTIONS[name]
  end

  # The pages of the level above the organisations (Belegungstabelle F48), by controller and
  # the actions that are pages of it (nil: every action). `key:` is the row of the level's
  # sidebar that stands for the page; a page without a row of its own (the form for a new
  # organisation, the help) marks none.
  LEVEL_PAGES = {
    'organisations' => { actions: %w[select new create], key: { 'select' => :overview } },
    'all_inboxes' => { actions: nil, key: :all_inboxes },
    # The conversations above the organisations (GET /conversations), a list of the level
    # like the inbox, for a person with conversations in one of their organisations.
    'all_conversations' => { actions: nil, key: :all_conversations },
    # The people above the organisations (GET /people), a list of the level like the inbox.
    'all_people' => { actions: nil, key: :all_people },
    'help' => { actions: nil, key: nil },
    # Reached from a link in a mail; signed in, it shows the level like any page outside an
    # organisation.
    'notification_unsubscribes' => { actions: nil, key: nil }
  }.each_value(&:freeze).freeze

  # The pages of "Mein Konto" (Belegungstabelle F44, F47), ONE list in data for every place
  # that asks (navigation plan D4): the account list (common/_account_nav_list, in the
  # sidebar of an account page and in the account layer), the sidebar's mode (an account
  # page shows this list) and the guard that every page without an organisation belongs to
  # the level or to the account (spec/architecture/sidebar_mode_guard_spec.rb).
  # `controller_names:` are the RAILS controller_names of the pages below the entry: the
  # row stays marked on each of them (the password, the display and the deletion of the
  # account belong to "Profil"). "Alle Organisationen" and "Alle Mitteilungen" are no account
  # pages: the level above the organisations has a sidebar of its own (F48).
  ACCOUNT_PAGES = [
    { key: :profile,          label_key: 'navigation.profile',             path_helper: :edit_user_registration_path,
      icon: 'bi bi-person-fill', controller_names: %w[registrations account_deletions cancel_account_deletions] },
    # Billing accounts hang on the account, not on an organisation (K1 revised): an owner
    # without any membership reaches them too. The app seats of an account
    # (BillingAccounts::AppSeatsController) are a page below it.
    { key: :billing_accounts, label_key: 'navigation.billing_accounts',    path_helper: :billing_accounts_path,
      icon: 'bi bi-receipt', controller_names: %w[billing_accounts app_seats] },
    { key: :data_export,      label_key: 'navigation.data_export',         path_helper: :user_data_export_path,
      icon: 'bi bi-download', controller_names: %w[user_data_exports] },
    { key: :api_tokens,       label_key: 'navigation.settings_api_tokens', path_helper: :users_personal_access_tokens_path,
      icon: 'bi bi-key', controller_names: %w[personal_access_tokens] },
    { key: :preferences,      label_key: 'navigation.preferences',         path_helper: :edit_user_preferences_path,
      icon: 'bi bi-person-gear', controller_names: %w[user_preferences] }
  ].each { |page| page[:controller_names].freeze }.each(&:freeze).freeze

  # Every controller of an account page, derived from the list above.
  ACCOUNT_PAGE_CONTROLLERS = ACCOUNT_PAGES.flat_map { |page| page[:controller_names] }.freeze

  # What the sidebar's middle shows, the ONE answer the layout renders by:
  #   :organisation  the app's entries and the projects of the organisation
  #   :management    the sections of its management area (common/_navigation_management)
  #   :account       a page of "Mein Konto" (ACCOUNT_PAGES): common/_navigation_account
  #   :level         every other page without an organisation, the level above them
  #                  (common/_navigation_level); LEVEL_PAGES names its rows
  #   nil            nobody is signed in
  # A function of the module, without a view: a controller may ask it in a before_action,
  # where calling `helpers` would freeze the instance variables (see section_key_for).
  def self.sidebar_mode_for(controller_name:, organisation:, signed_in:)
    return nil unless signed_in

    if organisation.present?
      section_key_for(controller_name) ? :management : :organisation
    else
      account_page?(controller_name) ? :account : :level
    end
  end

  # The modes whose pages carry the account layer (F47) with the name as its handle: every
  # signed-in page except an account page, whose sidebar already is the list. The layout and
  # the name row both ask this, so the layer and its handle cannot part.
  ACCOUNT_LAYER_MODES = %i[organisation management level].freeze

  def self.account_layer?(mode)
    ACCOUNT_LAYER_MODES.include?(mode)
  end

  # True on a page of "Mein Konto" (ACCOUNT_PAGES), by its controller.
  def self.account_page?(controller_name)
    ACCOUNT_PAGE_CONTROLLERS.include?(controller_name)
  end

  # The entry of ACCOUNT_PAGES a page belongs to (its key), nil elsewhere.
  def self.account_page_key_for(controller_name)
    ACCOUNT_PAGES.find { |page| page[:controller_names].include?(controller_name) }&.dig(:key)
  end

  def self.level_page?(controller_name, action_name)
    page = LEVEL_PAGES[controller_name]
    page.present? && (page[:actions].nil? || page[:actions].include?(action_name))
  end

  # The row of the level's sidebar the page stands for (:overview, :all_inboxes,
  # :all_conversations, :all_people), nil on
  # every other page. From the controller, never from the address: the sidebar of the
  # inbox is also redrawn by a stream whose request is a row action or the live redraw.
  def self.level_page_key_for(controller_name, action_name)
    return nil unless level_page?(controller_name, action_name)

    key = LEVEL_PAGES.dig(controller_name, :key)
    key.is_a?(Hash) ? key[action_name] : key
  end

  # The mode of the page being rendered. Cheap (a hash lookup), so not memoised.
  def sidebar_mode
    NavigationHelper.sidebar_mode_for(controller_name: controller_name, organisation: current_organisation,
                                      signed_in: user_signed_in?)
  end

  def level_page_key
    NavigationHelper.level_page_key_for(controller_name, action_name)
  end

  # The account pages, ready to render: label, path, icon and whether the page being
  # rendered belongs to the entry (from the controller, never from typed paths).
  def account_pages
    current = NavigationHelper.account_page_key_for(controller_name)
    ACCOUNT_PAGES.map do |page|
      { key: page[:key], label: t(page[:label_key]), path: public_send(page[:path_helper]), icon: page[:icon],
        active: sidebar_mode == :account && page[:key] == current }
    end
  end

  # Where "Zurück" of an account page leads (navigation plan D5): the page the reader came
  # from, kept as a path by AccountReturn when the account area was entered, else the
  # reader's home (ApplicationController#user_home_path).
  def account_return_path
    stored = session[AccountReturn::SESSION_KEY]
    ReturnPath.path?(stored) ? stored : user_home_path(current_user)
  end

  # True on any organisation-management page: a section, or a page below one. It switches
  # the sidebar to the management list and lights the gear in the organisation header.
  def management_section_active?
    !management_section_key.nil?
  end

  # The label of a section, for the page head: the head names the section.
  def management_section_label(key)
    tab = SETTINGS_TABS.find { |entry| entry[:key] == key.to_sym }
    t(tab.fetch(:label_key))
  end

  # The tabs of the members section (doc/verwaltung_seitennavigation_plan.md §5): the list
  # and the access overview, the second only for whom the matrix opens.
  def members_section_tabs(org)
    tabs = [{ key: :members, label: t('settings.members'), path: organisation_memberships_path(org) }]
    if policy(:access_matrix).index?
      tabs << { key: :access_matrix, label: t('views.organisations.access_matrix.index.title'),
                path: organisation_access_matrix_index_path(org) }
    end
    tabs
  end

  # The tabs of the AI section (AI_SECTION_TABS), a locked tab with the reason it is
  # locked. No policy per tab, unlike the members and the times area: every page of the
  # section answers account_admin? (app/policies/ai_*_policy.rb, PromptPersonaPolicy#index?),
  # the gate of each page that shows the row. And no query: the lock reads the column
  # ai_enabled and nothing else.
  def ai_section_tabs(org)
    ai_off = !org.ai_enabled?
    AI_SECTION_TABS.map do |tab|
      entry = { key: tab[:key], label: t(tab[:label_key]), path: public_send(tab[:path_helper], org) }
      next entry unless ai_off && tab[:needs_ai]

      entry.merge(locked: true, locked_title: t('views.organisations.ai_overview.tabs.locked'))
    end
  end

  # Where "‹ Zurück" of the management list leads: the app page the reader came from
  # (Organisations::ManagementReturn keeps it in the session when the area is entered),
  # the dashboard if there is none or it belongs to another organisation.
  def management_return_path(org)
    stored = session[Organisations::ManagementReturn::SESSION_KEY]
    root = organisation_root_path(organisation_id: org.id)
    stored.is_a?(String) && (stored == root || stored.start_with?("#{root}/", "#{root}?")) ? stored : root
  end

  # The tabs of the times area this reader may open (TIMES_TABS, policy applied).
  def times_area_tabs(org)
    TIMES_TABS.filter_map do |tab|
      next if tab[:policy] && !policy(tab[:policy].first).public_send(tab[:policy].last)

      { key: tab[:key], label: t(tab[:label_key]), path: public_send(tab[:path_helper], org) }
    end
  end

  # True on every page of the times area (the list and the billings). Drives the
  # sidebar "Zeiten" active-state: the entry stays lit however deep the reader is.
  def times_section_active?
    TIMES_TAB_CONTROLLERS.include?(controller_name)
  end

  # True on "Alle Meetings" and on the glossary (MEETINGS_SECTION_CONTROLLERS).
  def meetings_section_active?
    MEETINGS_SECTION_CONTROLLERS.include?(controller_name)
  end

  # Can the current user reach organisation management? Port of the inline gate the nav
  # partial used: account admin, or any of the account-management permissions (seeing roles
  # already counts — read access to the management area). Guards on current_user (nil ⟺
  # signed out), which is exactly what user_signed_in? checked but is unit-testable in isolation.
  def can_manage_organisation?(organisation)
    return false unless organisation && current_user

    current_user.account_admin_in?(organisation) ||
      %w[manage_users create_users change_user_roles see_roles modify_roles].any? do |action|
        current_user.has_permission_in_organisation?(organisation, 'accounts', action)
      end
  end

  # Can the current user invite members? A strict SUBSET of #can_manage_organisation?
  # (only the two user-creating permissions), so every inviter also reaches management.
  def can_invite_to_organisation?(organisation)
    return false unless organisation && current_user

    current_user.account_admin_in?(organisation) ||
      %w[manage_users create_users].any? do |action|
        current_user.has_permission_in_organisation?(organisation, 'accounts', action)
      end
  end
end
