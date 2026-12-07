# frozen_string_literal: true

require 'rails_helper'

# What: NavigationHelper: the org-nav permission gates + the single source for the management sections.
# Type: Helper (unit) spec.
# Why:  The request spec can only reach realizable permission states; this pins the LOGIC the plan
#       cares about but that a stored Permission cannot express, at the DECISION POINTS:
#         - can_invite_to_organisation? is a STRICT SUBSET of can_manage_organisation?, and each
#           whitelisted action lands in the right gate (positive iteration — catches a shrunk list);
#         - the section list is a fixed contract (keys, order, controller, path), asserted
#           DECOUPLED from SETTINGS_TABS so a reorder/rename/removal breaks a test rather than
#           silently drifting the sidebar's management list and the section a page marks, which
#           both derive from it.
RSpec.describe NavigationHelper, type: :helper do
  # Actions that grant management but NOT invite (the strict-subset boundary), and the two that
  # grant BOTH. Locals (not constants) so they drive example generation without leaking a constant;
  # hardcoded on purpose — mirroring the helper's own lists would make the test tautological, an
  # explicit restatement is what turns a shrunk gate list into a red test.
  management_only_actions = %w[change_user_roles see_roles modify_roles]
  invite_also_actions     = %w[manage_users create_users]

  describe 'organisation permission gates' do
    let(:organisation) { build_stubbed(:organisation) }
    let(:current_user) { instance_double(User) }

    before do
      allow(helper).to receive(:current_user).and_return(current_user)
      allow(current_user).to receive(:account_admin_in?).with(organisation).and_return(false)
      # Default: no accounts permission unless a spec grants a specific one.
      allow(current_user).to receive(:has_permission_in_organisation?).and_return(false)
    end

    def grant(action)
      allow(current_user).to receive(:has_permission_in_organisation?)
        .with(organisation, 'accounts', action).and_return(true)
    end

    management_only_actions.each do |action|
      it "grants management but NOT invite via accounts/#{action} (strict subset)" do
        grant(action)
        expect(helper.can_manage_organisation?(organisation)).to be(true)
        expect(helper.can_invite_to_organisation?(organisation)).to be(false)
      end
    end

    invite_also_actions.each do |action|
      it "grants BOTH management and invite via accounts/#{action}" do
        grant(action)
        expect(helper.can_manage_organisation?(organisation)).to be(true)
        expect(helper.can_invite_to_organisation?(organisation)).to be(true)
      end
    end

    it 'grants nothing to a member with no accounts permission' do
      expect(helper.can_manage_organisation?(organisation)).to be(false)
      expect(helper.can_invite_to_organisation?(organisation)).to be(false)
    end

    it 'grants both to an account admin regardless of individual permissions' do
      allow(current_user).to receive(:account_admin_in?).with(organisation).and_return(true)

      expect(helper.can_manage_organisation?(organisation)).to be(true)
      expect(helper.can_invite_to_organisation?(organisation)).to be(true)
    end

    it 'is false for a signed-out visitor' do
      allow(helper).to receive(:current_user).and_return(nil)

      expect(helper.can_manage_organisation?(organisation)).to be(false)
      expect(helper.can_invite_to_organisation?(organisation)).to be(false)
    end
  end

  # The times area (the one time list and the billings): same contract as the
  # management sections, same reason. The subnav renders TIMES_TABS and the sidebar
  # entry "Zeiten" derives its highlight from the same list.
  describe 'times tabs are a fixed contract' do
    let(:expected_key_to_controller) do
      { times: 'time_sessions', billings: 'time_session_groups' }
    end

    it 'has exactly these keys, in this order, on these controllers' do
      expect(described_class::TIMES_TABS.map { |tab| [tab[:key], tab[:controller_name]] })
        .to eq(expected_key_to_controller.to_a)
    end

    it 'lights the times section on each tab controller and nowhere else' do
      expected_key_to_controller.each_value do |controller|
        allow(helper).to receive(:controller_name).and_return(controller)
        expect(helper.times_section_active?).to be(true), "expected active on '#{controller}'"
      end

      %w[projects tickets organisation_settings].each do |controller|
        allow(helper).to receive(:controller_name).and_return(controller)
        expect(helper.times_section_active?).to be(false), "unexpectedly active on '#{controller}'"
      end
    end
  end

  describe '#meetings_section_active?' do
    it 'lights "Meetings" on the list of all meetings and on the glossary, nowhere else' do
      %w[meetings_overview glossary].each do |controller|
        allow(helper).to receive(:controller_name).and_return(controller)
        expect(helper.meetings_section_active?).to be(true), "expected active on '#{controller}'"
      end

      %w[meetings people time_sessions projects].each do |controller|
        allow(helper).to receive(:controller_name).and_return(controller)
        expect(helper.meetings_section_active?).to be(false), "unexpectedly active on '#{controller}'"
      end
    end
  end

  describe 'management sections are a fixed contract' do
    # Explicit, DECOUPLED expectation (key => controller_name), in the sidebar's order. The sidebar's
    # management list renders these and management_section_key finds a page's section in the SAME
    # source; pinning them here means a reorder, rename, removal, or wrong controller mapping breaks
    # a test.
    let(:expected_key_to_controller) do
      {
        general: 'organisation_settings',
        members: 'memberships',
        roles: 'roles',
        archive: 'archives',
        tags: 'tags',
        appearance: 'appearances',
        ai: 'ai_overviews',
        import: 'codebase_import_files',
        billing: 'billing'
      }
    end

    it 'maps exactly these nine keys to these controllers, in this order' do
      actual = NavigationHelper::SETTINGS_TABS.map { |tab| [tab[:key], tab[:controller_name]] }
      expect(actual).to eq(expected_key_to_controller.to_a)
    end

    it 'counts each section controller as the management area, and no other' do
      expected_key_to_controller.each_value do |controller|
        allow(helper).to receive(:controller_name).and_return(controller)
        expect(helper.management_section_active?).to be(true), "expected active on '#{controller}'"
      end

      allow(helper).to receive(:controller_name).and_return('projects')
      expect(helper.management_section_active?).to be(false)
    end

    # THE trap of the S2 move (doc/ki_bereich_navigation_plan.md §7): the three AI pages
    # used to be entries of the old tab row, so management_section_active? saw them through
    # SETTINGS_TABS. The sidebar lists the AI section once ("KI", the hub), so the other
    # pages are not in that list, and without AI_AREA_CONTROLLERS each of them would leave
    # the area: the sidebar would show the app's entries while the reader stands in the
    # middle of the section. Pinned per controller, not as a set comparison, so the failure
    # names the page that fell out.
    it 'keeps every page of the KI section in the management area' do
      %w[ai_settings ai_sync_statuses prompt_personas ai_usages ai_protocols ai_configurations].each do |controller|
        allow(helper).to receive(:controller_name).and_return(controller)
        expect(helper.management_section_active?).to be(true), "'#{controller}' left the management area"
        expect(helper.management_section_key).to eq(:ai)
      end
    end

    # The sidebar lists the sections while the area is open (2026-11-11): a page below a
    # section marks that section, so the access overview and the invitation form mark
    # the members.
    it 'names the section of a page below one' do
      { 'access_matrix' => :members, 'invitations' => :members, 'memberships' => :members,
        'organisation_settings' => :general, 'projects' => nil }.each do |controller, key|
        allow(helper).to receive(:controller_name).and_return(controller)
        expect(helper.management_section_key).to eq(key), controller
      end
    end

    it 'gives every section a sign and a block, the account last and leading out' do
      tabs = NavigationHelper::SETTINGS_TABS
      expect(tabs.map { |tab| tab[:icon] }).to all(start_with('bi-'))
      expect(tabs.map { |tab| tab[:group] }.chunk_while { |a, b| a == b }.map(&:first)).to eq(%i[organisation uses account])
      expect(tabs.select { |tab| tab[:leaves] }.map { |tab| tab[:key] }).to eq([:billing])
    end

    it 'resolves each section to its real route with a present label' do
      organisation = create(:organisation, data_import_enabled: true)
      sections = helper.management_sections(organisation)

      expect(sections.map { |section| section[:key] }).to eq(expected_key_to_controller.keys)
      expect(sections.map { |section| section[:label] }).to all(be_present)
      expect(sections.to_h { |section| [section[:key], section[:path]] }).to eq(
        general: organisation_settings_path(organisation),
        members: organisation_memberships_path(organisation),
        roles: organisation_roles_path(organisation),
        archive: organisation_archives_path(organisation),
        tags: organisation_tags_path(organisation),
        appearance: organisation_appearance_path(organisation),
        ai: organisation_ai_overview_path(organisation),
        import: organisation_codebase_import_files_path(organisation),
        billing: organisation_billing_path(organisation)
      )
    end

    # `all(be_present)` above cannot see a MISSING English key: config/initializers/i18n.rb
    # sets fallbacks = [:de], so an absent en translation silently renders the German one
    # and be_present is satisfied. The archive section, the newest when this was written, is
    # therefore pinned on the literal word per locale. (Doing the same for the other seven is
    # a change of its own.)
    it 'spells the archive section in the viewer locale, not in the German fallback' do
      organisation = create(:organisation)

      de = I18n.with_locale(:de) { helper.management_sections(organisation) }
      en = I18n.with_locale(:en) { helper.management_sections(organisation) }

      expect(de.find { |section| section[:key] == :archive }[:label]).to eq('Archiv')
      expect(en.find { |section| section[:key] == :archive }[:label]).to eq('Archive')
    end

    # The import section is `gate:`d on an operator flag that is OFF for every new
    # organisation. Asserted on the KEY LIST rather than on the absence of one entry,
    # so a gate that accidentally swallowed a neighbouring section would fail here too.
    it 'drops the gated import section for an organisation whose flag is off, keeping the rest' do
      organisation = create(:organisation)
      expect(organisation.data_import_enabled?).to be(false), 'expected the flag to default to off'

      keys = helper.management_sections(organisation).map { |section| section[:key] }

      expect(keys).to eq(expected_key_to_controller.keys - [:import])
    end
  end

  # The AI section's own tab row (doc/verwaltung_seitennavigation_plan.md S3): the hub
  # first, then its pages. Pinned on literal routes and literal words per locale, DECOUPLED
  # from AI_SECTION_TABS, so a reorder, a wrong route or a missing English key breaks a
  # test (be_present cannot see the last one: fallbacks = [:de]).
  describe '#ai_section_tabs' do
    # The factory switches AI on for every organisation; the lock is the case here.
    let(:organisation) { create(:organisation, :ai_disabled) }

    def keys(tabs) = tabs.map { |tab| tab[:key] }

    it 'lists the six pages of the section in this order, each on its route' do
      tabs = helper.ai_section_tabs(organisation)

      expect(tabs.map { |tab| [tab[:key], tab[:path]] }).to eq(
        [
          [:overview, organisation_ai_overview_path(organisation)],
          [:access, organisation_ai_settings_path(organisation)],
          [:usage, organisation_ai_usage_path(organisation)],
          [:index, organisation_ai_sync_status_path(organisation)],
          [:personas, organisation_prompt_personas_path(organisation)],
          [:protocol, organisation_ai_protocol_path(organisation)]
        ]
      )
    end

    it 'names every tab in the viewer locale, not in the German fallback' do
      de = I18n.with_locale(:de) { helper.ai_section_tabs(organisation) }
      en = I18n.with_locale(:en) { helper.ai_section_tabs(organisation) }

      expect(de.map { |tab| tab[:label] }).to eq(%w[Übersicht Zugang Verbrauch Indexierung Chat-Personas Protokoll])
      expect(en.map { |tab| tab[:label] }).to eq(['Overview', 'Access', 'Usage', 'Indexing', 'Chat personas', 'Protocol'])
    end

    # As the hub's rows (§7a, 2): with AI off a prospect still sees what the section holds.
    # Zugang and Protokoll stay open: the access is set up BEFORE switching on, and the
    # protocol keeps the record of a switch-off.
    it 'locks Verbrauch, Indexierung and Chat-Personas while AI is off, each with the reason' do
      de = I18n.with_locale(:de) { helper.ai_section_tabs(organisation) }
      en = I18n.with_locale(:en) { helper.ai_section_tabs(organisation) }

      locked = de.select { |tab| tab[:locked] }
      expect(keys(locked)).to eq(%i[usage index personas])
      expect(locked.map { |tab| tab[:locked] }).to all(be(true))
      expect(keys(de.reject { |tab| tab[:locked] })).to eq(%i[overview access protocol])

      expect(de.filter_map { |tab| tab[:locked_title] }).to eq(['Öffnet sich, sobald die KI eingeschaltet ist'] * 3)
      expect(en.filter_map { |tab| tab[:locked_title] }).to eq(['Opens once AI is switched on'] * 3)
    end

    it 'opens every tab once AI is on' do
      tabs = helper.ai_section_tabs(create(:organisation, ai_enabled: true))

      expect(keys(tabs)).to eq(%i[overview access usage index personas protocol])
      expect(tabs.select { |tab| tab[:locked] }).to be_empty
      expect(tabs.filter_map { |tab| tab[:locked_title] }).to be_empty
    end

    # Every page of the section renders this row, so it must stay free: the lock reads the
    # column, and no policy per tab is asked (all six pages answer account_admin?).
    it 'decides the lock on the column ai_enabled alone, without a query' do
      org = organisation # created before the capture starts

      expect(capture_sql { helper.ai_section_tabs(org) }).to be_empty
    end
  end

  # What the sidebar's middle shows (Belegungstabelle F44, F48): ONE owner, asked by the
  # layout and callable without a view (a controller may ask it in a before_action).
  describe '.sidebar_mode_for (the one owner of the sidebar middle)' do
    let(:organisation) { build_stubbed(:organisation) }
    # Every controller the router names, so a new controller is in the table by itself.
    let(:controllers) do
      Rails.application.routes.routes.filter_map { |route| route.defaults[:controller] }.uniq
           .map { |path| path.split('/').last }.uniq
    end

    def mode(name, organisation: nil, signed_in: true)
      described_class.sidebar_mode_for(controller_name: name, organisation: organisation, signed_in: signed_in)
    end

    it 'answers :management on every controller section_key_for names, :organisation on every other, inside an organisation' do
      expect(controllers.size).to be > 50
      controllers.each do |name|
        expected = described_class.section_key_for(name) ? :management : :organisation
        expect(mode(name, organisation: organisation)).to eq(expected), "#{name} inside an organisation"
      end
    end

    it 'names every section controller and every page below one :management' do
      (described_class::SETTINGS_TAB_CONTROLLERS + described_class::MANAGEMENT_PAGE_SECTIONS.keys).each do |name|
        expect(mode(name, organisation: organisation)).to eq(:management), name
      end
    end

    it 'answers :level on the pages of the level, without an organisation' do
      %w[organisations all_inboxes help].each { |name| expect(mode(name)).to eq(:level), name }
    end

    # The people above the organisations: a page of the level with a row of its own.
    it 'answers :level on the people page above the organisations' do
      expect(mode('all_people')).to eq(:level)
      expect(described_class.level_page?('all_people', 'index')).to be(true)
    end

    it 'names the row of the level a page stands for, from its controller' do
      key = ->(controller, action) { described_class.level_page_key_for(controller, action) }

      expect(key.call('all_people', 'index')).to eq(:all_people)
      expect(key.call('all_inboxes', 'index')).to eq(:all_inboxes)
      expect(key.call('all_inboxes', 'mark_read')).to eq(:all_inboxes)
      expect(key.call('organisations', 'select')).to eq(:overview)
      expect(key.call('organisations', 'new')).to be_nil
      expect(key.call('help', 'show')).to be_nil
      expect(key.call('people', 'index')).to be_nil
    end

    # PR 3: an account page is a controller ACCOUNT_PAGES names; every other page without an
    # organisation is the level (spec/architecture/sidebar_mode_guard_spec.rb holds the rest).
    it 'answers :account on every controller of ACCOUNT_PAGES and :level on every other, without an organisation' do
      account = described_class::ACCOUNT_PAGES.flat_map { |page| page[:controller_names] }
      expect(account).to contain_exactly('registrations', 'account_deletions', 'cancel_account_deletions',
                                         'billing_accounts', 'app_seats', 'user_data_exports',
                                         'personal_access_tokens', 'user_preferences')
      controllers.each do |name|
        expect(mode(name)).to eq(account.include?(name) ? :account : :level), "#{name} without an organisation"
      end
    end

    it 'answers nil for a visitor who is not signed in' do
      expect(mode('organisations', signed_in: false)).to be_nil
    end

    it 'keeps the account pages a frozen list in this order, each with a label, a path and an icon' do
      expect(described_class::ACCOUNT_PAGES).to be_frozen
      expect(described_class::ACCOUNT_PAGES.map { |page| page[:key] })
        .to eq(%i[profile billing_accounts data_export api_tokens preferences])
      described_class::ACCOUNT_PAGES.each do |page|
        expect(page).to be_frozen
        expect(I18n.t(page[:label_key], default: nil)).to be_present
        expect(page[:icon]).to start_with('bi bi-')
        expect(Rails.application.routes.url_helpers.public_send(page[:path_helper])).to start_with('/')
      end
    end

    it 'gives the account layer to every signed-in mode but the account, in one place' do
      expect(%i[organisation management level account].select { |m| described_class.account_layer?(m) })
        .to eq(%i[organisation management level])
      expect(described_class.account_layer?(nil)).to be(false)
    end

    it 'is called on the module, without a view' do
      expect(described_class).to respond_to(:sidebar_mode_for)
    end
  end
end
