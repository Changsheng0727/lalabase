# frozen_string_literal: true

require 'rails_helper'

# What: every controller of this application that answers a route outside
#   /org/:organisation_id carries Pundit's tripwire (`after_action :verify_authorized`
#   or `:verify_policy_scoped`, its own or inherited), or names its reason here.
# Why: under /org/ the organisation in the address is checked against an active
#   membership before any action runs (Organisations::BaseController). Outside it no
#   tenant guards a lookup: BillingAccountsController finds an Account by a bare id
#   and is safe only because every action asks its policy. An action added without
#   that question would answer with somebody else's record, and nothing would turn
#   red. The tripwire turns it red; this guard keeps a new tenant-free controller
#   from arriving without one.
# How: the routes come from the router, the tripwire from the class's callback
#   chain, which is what Rails runs: it sees an inherited tripwire (Api::V1) and a
#   skip_after_action (Api::V1::NotificationsController), and a line of text would
#   see neither. Nothing is requested and nothing is patched.
# Not seen: an action that does authorize, but the wrong record; a tripwire with a
#   condition (`unless: -> { action_name == 'index' }`) counts as carried. A
#   controller of a gem is not ours to change and is left out.
module GlobalEndpointAuthorizationGuard
  TRIPWIRES = %i[verify_authorized verify_policy_scoped].freeze
  ORGANISATION_SCOPE = '/org/:organisation_id'

  # A family that answers without Pundit by design, named by its base class.
  FAMILIES = {
    'Admin::ApplicationController' => 'the operator area: a Beuser login of its own (Admin::Authentication), no User, no Pundit',
    'Api::Auth::BaseController' => 'the sign-in door: nobody is signed in yet, AppSessions::Authentication is the check',
    'Api::Public::BaseController' => 'anonymous and read-only, names nothing of a person or an organisation',
    'Api::Provisioning::BaseController' => 'the website door: a shared secret, and Actors::CreateSignup is the rule',
    'DeviseController' => "Devise's pages around the sign-in: they act on the account in the session or in a token"
  }.freeze

  # One controller each, one line each. An entry whose controller carries the tripwire
  # now, or no longer exists, is red: the list only shrinks.
  WITHOUT_TRIPWIRE = {
    'RootController' => 'the bare domain: a redirect and nothing else',
    'LegalPagesController' => "the instance's legal texts, public by purpose",
    'HelpController' => 'the handbook, the same text for everybody',
    'SessionTouchController' => 'a poll that only tells the age of the session it comes with',
    'Sessions::HandoffStartsController' => 'the login hand-off, first step; Sessions::HostHandoff is the rule',
    'Sessions::HandoffsController' => 'the login hand-off, token step; Sessions::HostHandoff is the rule',
    'Sessions::ClaimsController' => 'the login hand-off, last step; Sessions::HostHandoff is the rule',
    'Users::SignupHandoffsController' => "the website's one-time sign-in link; Signups::Handoff is the rule",
    'Webhooks::EmailController' => "mail providers' webhooks, each checked by the provider's signature",
    'Webhooks::RepositoriesController' => "GitHub's push webhook, checked by the repository's own HMAC secret",
    'NotificationUnsubscribesController' => 'the signed link of a mail; verify_token is the check',
    'Api::McpController' => 'a token door: each tool call authorizes inside Mcp::ToolCall',
    'Api::V1::NotificationsController' => 'skips it on purpose: InboxQuery applies the token reach and the recipient',
    'AccountDeletionsController' => "the person's own account; no id in the address",
    'CancelAccountDeletionsController' => "the person's own account; no id in the address",
    'UserDataExportsController' => "the person's own export, a singular resource without an id",
    'UserPreferencesController' => "the person's own preferences; no id in the address",
    'CockpitSettingsController' => "the person's own cockpit settings; no id in the address",
    'OrganisationsController' => "the picker reads the person's own active memberships; new and create authorize",
    'AllInboxesController' => 'above the organisations: each organisation read under its tenant by Notification.readable',
    'AllConversationsController' => 'above the organisations: each organisation read under its tenant by Conversation.visible_to',
    'AllPeopleController' => 'above the organisations: each organisation read under its tenant by People::Lookup',
    'AllPeople::MergesController' => "the reader's own merge notes; the actors take organisations from active memberships",
    'Users::PersonalAccessTokensController' => 'legacy: authorizes and scopes every action, the tripwire is still to add',
    'Api::ViewStatesController' => 'legacy: authorizes the record it reads, the tripwire is still to add'
  }.freeze

  # Routed in development only (config/routes.rb), so the router of the test run does
  # not show it: kept here for the day the guard runs elsewhere, and checked for its
  # tripwire, not for its route.
  DEVELOPMENT_ONLY = {
    'StyleGuideController' => 'samples of the design system in development, no record of anybody'
  }.freeze

  module_function

  def reason_for(name)
    WITHOUT_TRIPWIRE[name] || DEVELOPMENT_ONLY[name]
  end

  def own_controller?(klass)
    file = Object.const_source_location(klass.name)&.first
    file.present? && file.start_with?(Rails.root.join('app/controllers').to_s)
  end

  def tripwire?(klass)
    klass._process_action_callbacks.any? { |callback| callback.kind == :after && TRIPWIRES.include?(callback.filter) }
  end

  def family_of(klass)
    FAMILIES.keys.find { |base| klass <= base.constantize }
  end

  # Controller class => the paths it answers outside /org/:organisation_id.
  def global_controllers
    Rails.application.routes.routes.each_with_object({}) do |route, found|
      name = route.defaults[:controller]
      path = route.path.spec.to_s
      next if name.blank? || path.start_with?(ORGANISATION_SCOPE)

      klass = "#{name.camelize}Controller".safe_constantize
      next unless klass && own_controller?(klass)

      (found[klass] ||= []) << path
    end
  end
end

RSpec.describe 'Tenant-free controllers carry the Pundit tripwire', :ci_guard do
  let(:guard) { GlobalEndpointAuthorizationGuard }
  let(:global) { guard.global_controllers }

  it 'finds the controllers it is meant to cover' do
    expect(global.keys).to include(BillingAccountsController, Webhooks::RepositoriesController,
                                   Api::V1::TicketsController, Admin::UsersController)
    expect(global.keys).not_to include(Organisations::PersonalTasksController)
  end

  it 'finds a tripwire or a reason for every one of them' do
    missing = global.keys.reject do |klass|
      guard.tripwire?(klass) || guard.family_of(klass) || guard.reason_for(klass.name)
    end

    message = 'A controller outside /org/:organisation_id without after_action :verify_authorized ' \
              'or :verify_policy_scoped. Declare it, or add a one-line reason to WITHOUT_TRIPWIRE.'
    expect(missing.map { |klass| "#{klass.name} (#{global[klass].first})" }).to be_empty, message
  end

  it 'keeps no entry that has become untrue' do
    stale = (guard::WITHOUT_TRIPWIRE.keys + guard::DEVELOPMENT_ONLY.keys).filter_map do |name|
      klass = name.safe_constantize
      next "#{name}: no such controller" unless klass
      next "#{name}: carries the tripwire now, remove the entry" if guard.tripwire?(klass)
      next "#{name}: covered by its family #{guard.family_of(klass)}" if guard.family_of(klass)
      next if guard::DEVELOPMENT_ONLY.key?(name)
      next "#{name}: answers no route outside /org/ any more" unless global.key?(klass)
    end

    expect(stale).to be_empty
  end

  it 'names families that exist and have members here' do
    empty = guard::FAMILIES.keys.reject do |base|
      klass = base.safe_constantize
      klass && global.keys.any? { |controller| controller < klass }
    end

    expect(empty).to be_empty
  end

  it 'holds the tripwire where a container is found by a bare id' do
    # Both resolve their record without a guarding scope of their own (an Account by its
    # id; a personal task inside the tenant, owner checked by the policy) and rely on
    # authorize in every action.
    expect(guard.tripwire?(BillingAccountsController)).to be(true)
    expect(guard.tripwire?(Organisations::PersonalTasksController)).to be(true)
  end
end
