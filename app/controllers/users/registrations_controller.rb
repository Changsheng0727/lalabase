# frozen_string_literal: true

# app/controllers/users/registrations_controller.rb
module Users
  class RegistrationsController < Devise::RegistrationsController
    layout :determine_layout

    # The value of account_tab the password form sends (see #respond_with).
    PASSWORD_TAB = 'password'

    # The flash each domain refusal of Actors::CreateSignup gets on the form.
    SIGNUP_REJECTIONS = {
      terms_not_accepted: 'flash.registrations.accept_terms',
      disposable_email: 'flash.registrations.disposable_email',
      organisation_creation_failed: 'flash.registrations.organisation_creation_failed'
    }.freeze

    # The app-wide default (default_protect_from_forgery) is already :exception;
    # this line restates it on purpose. Registration needs no session, so a :null_session strategy here
    # would let a forged cross-site POST still create accounts. Keeping the
    # strategy explicit means a change to the app-wide default cannot weaken
    # this controller (pinned by
    # spec/requests/users/registrations_onboarding_spec.rb).
    protect_from_forgery with: :exception
    # The password tab of the account page is Devise's edit with other fields, so it
    # needs the same signed-in scope as #edit. ⚠️ Declaring the callback again REPLACES
    # Devise's own declaration (Rails keeps one entry per callback name), so the list
    # repeats Devise's three actions; with only: :edit_password, #edit and #update
    # lost their resource.
    prepend_before_action :authenticate_scope!, only: %i[edit update destroy edit_password update_display] # rubocop:disable Rails/LexicallyScopedActionFilter -- edit, update and destroy are Devise's, inherited
    include BotTrapProtected
    include AccountProfileHelper
    skip_before_action :load_tenant_from_session
    before_action :configure_permitted_parameters, if: :devise_controller?

    # The form asks the same question build_resource does: with a redeemable
    # invitation the address is fixed, so the page shows it instead of an input.
    helper_method :valid_invitation

    # Registration-closed check runs BEFORE the bot trap: otherwise a closed
    # instance still answers the honeypot with a fake "welcome, you registered"
    # and answers a bad timestamp with the full sign-up form in the body -- a
    # form #new never renders when registration is off. Declared ahead of
    # protect_from_bots so this before_action fires first.
    before_action :ensure_registration_allowed, only: :create

    # Honeypot + signed render timestamp. Only on create -- #new has no
    # submission to judge, and the fields are rendered there.
    protect_from_bots only: :create

    def new
      # Disable ActsAsTenant for registration
      ActsAsTenant.without_tenant do
        @invitation = invitation_from_token

        # Check whether registrations are allowed (invitations are always allowed)
        unless SystemSetting.allow_registration? || @invitation
          @registration_disabled_message = SystemSetting.registration_disabled_message
          render 'registration_disabled', layout: 'application_auth' and return
        end

        # Self-registration lives on a separate website for this instance
        # (website split, W4). Off unless LALABASE_SIGNUP_URL is set, so a
        # self-hosted instance keeps serving this form.
        #
        # An INVITED guest stays here whatever is configured: the website form
        # cannot redeem a token, so sending them there would quietly create a
        # NEW organisation instead of joining the one that invited them.
        #
        # 302, not 301: a permanent redirect outlives unsetting the variable,
        # and rolling the switch back is the whole fallback plan.
        #
        # #create is deliberately NOT redirected. A form already open in
        # someone else tab must still submit rather than lose what they
        # typed, and it reaches the same actor the website calls.
        if @invitation.nil? && signup_hosted_elsewhere?
          redirect_to hosted_signup_url, allow_other_host: true, status: :found
          return
        end

        # An invitation prefills the invited address in #build_resource.
        super
      end
    end

    def create
      # Disable ActsAsTenant for registration
      ActsAsTenant.without_tenant do
        # Registration-closed is already enforced by ensure_registration_allowed
        # (before the bot trap); @invitation is set there and reused here.
        @invitation = invitation_from_token
        next create_self_signup unless valid_invitation

        # --- Invitation ------------------------------------------------------
        # Joins the inviting organisation: no own organisation, no onboarding
        # seed, no acquisition source, no confirmation mail. The write belongs to
        # Actors::AcceptInvitation, the actor the acceptance page calls as well.

        # Enforce the terms/privacy consent checkbox server-side.
        reject_signup('flash.registrations.accept_terms') and return unless terms_accepted?

        accept_invitation_by_signup
      end
    end

    # DELETE /users. Devise's own action destroyed the row at once: no password,
    # no grace period, no deletion log. Account deletion has one door, the
    # AccountDeletionsController with DeleteAccountService behind it.
    def destroy
      redirect_to new_account_deletion_path
    end

    # PATCH /users/edit/display: the second form of the profile tab, what the others
    # see of the person (the picture, which email). Saved WITHOUT the current password,
    # which is why it is no part of #update: Devise's update_with_password demanded the
    # password for a picture (user decision 04.09.2026). It lived on the preferences
    # page until 2026-11-12; it says how others see the person, not how the application
    # behaves for them.
    #
    # Written on a copy of the account, as Devise's #update does: a refused save
    # re-renders the tab with what was sent, while `resource` and current_user (the
    # other form, the layout, the hint under the login address) stay the saved account.
    def update_display
      @display_user = resource_class.to_adapter.get!(resource.to_key)
      if User::ProfileDisplayForm.new(@display_user).update(params[:user])
        redirect_to account_display_path, notice: t('views.devise.registrations.edit.display.saved')
      else
        # formats: the tab has an HTML template only, whatever the client accepts.
        render :edit, formats: [:html], status: :unprocessable_entity
      end
    end

    private

    # --- Self-registration (Actors::CreateSignup) ----------------------------
    # The actor decides and writes; this controller keeps what belongs to the web
    # form: the param shapes, the session's acquisition source, the flash, the
    # Devise sign-in and the redirect. The provisioning endpoint for the separate
    # website calls the same actor (website split, step W2).

    def create_self_signup
      signup = Actors::CreateSignup.new(**self_signup_arguments)
      result = signup.call
      return respond_to_failed_signup(result) unless result.success?

      # The source belongs to the account now; left behind, it would attach the
      # same origin to a second account created from the same browser.
      forget_acquisition_source
      respond_to_signup(result.resource)
    end

    def self_signup_arguments
      form = sign_up_params
      {
        email: form[:email], password: form[:password], password_confirmation: form[:password_confirmation],
        first_name: form[:first_name], last_name: form[:last_name],
        language: I18n.locale.to_s, terms_accepted: terms_accepted? == true,
        organisation_name: user_form_scalar(:organisation_name),
        acquisition: stored_acquisition_source,
        request: request,
        # request.ip and not remote_ip: the address Rack::Attack keys this door's
        # limits on, so the brake closes the bucket it counted in.
        client_ip: request.ip
      }
    end

    # Twin of the persisted branch of Devise::RegistrationsController#create, which
    # cannot be reused because it saves the resource itself. Keep the two in step
    # when Devise changes: the bot trap's pretend success is compared against this
    # response (spec/requests/users/bot_trap_spec.rb).
    def respond_to_signup(user)
      self.resource = user
      if resource.active_for_authentication?
        set_flash_message! :notice, :signed_up
        sign_up(resource_name, resource)
        respond_with resource, location: after_sign_up_path_for(resource)
      else
        set_flash_message! :notice, :"signed_up_but_#{resource.inactive_message}"
        expire_data_after_sign_in!
        respond_with resource, location: after_inactive_sign_up_path_for(resource)
      end
    end

    # --- Sign-up with an invitation token (Actors::AcceptInvitation) ---------
    # The second door of an invitation, beside the acceptance page. The actor
    # creates the account, the membership, the stamp and the activities in one
    # transaction; this controller keeps the form's param shapes and the answer.
    #
    # current_user is nil on purpose: Devise lets nobody who is signed in reach
    # #create (require_no_authentication), so this door only ever creates accounts.
    def accept_invitation_by_signup
      form = sign_up_params
      actor = Actors::AcceptInvitation.new(
        invitation: valid_invitation, current_user: nil,
        password: form[:password], password_confirmation: form[:password_confirmation],
        first_name: form[:first_name], last_name: form[:last_name],
        language: I18n.locale.to_s, request: request
      )
      result = actor.call
      return respond_to_signup(actor.created_user) if result.success?

      respond_to_refused_invitation(actor, result)
    end

    def respond_to_refused_invitation(actor, result)
      case result.code
      when :validation_failed
        show_refused_invitation_signup(actor, result)
      when :invitation_requires_sign_in
        # The address has an account already. As on the acceptance page: through
        # the sign-in, then to that page, where the signed-in account accepts.
        store_location_for(:user, main_app.organisation_accept_invitation_path(
                                    organisation_id: valid_invitation.organisation_id, token: valid_invitation.token
                                  ))
        redirect_to new_user_session_path, alert: t('flash.accept_invitations.sign_in_required')
      when :guest_role_taken
        redirect_to root_path, alert: result.errors.to_sentence
      when :domain_error
        # Accepted, run out or withdrawn between the check above and the actor's
        # lock on the row (a second click, another tab).
        redirect_to root_path, notice: t('flash.accept_invitations.invalid_invitation')
      else
        raise "Invitation sign-up failed (#{result.code}): #{result.errors.join(', ')}"
      end
    end

    # Twin of the failed branch of Devise's #create: the unsaved account carries
    # the errors the form shows. Rendered by name and not through respond_with: a
    # refusal that left the account itself without an error would read as a
    # success to the responder.
    def show_refused_invitation_signup(actor, result)
      self.resource = actor.unsaved_user || resource_class.new(sign_up_params)
      clean_up_passwords(resource)
      set_minimum_password_length
      flash.now[:alert] = result.errors.to_sentence if resource.errors.empty?
      render :new, layout: 'application_auth', status: :unprocessable_entity
    end

    def respond_to_failed_signup(result)
      case result.code
      when *SIGNUP_REJECTIONS.keys
        reject_signup(SIGNUP_REJECTIONS.fetch(result.code))
      when :validation_failed
        # Twin of the failed branch of Devise's #create: the unsaved user carries
        # the errors the form shows.
        self.resource = result.resource
        clean_up_passwords(resource)
        set_minimum_password_length
        respond_with resource
      when :registration_closed
        flash[:alert] = SystemSetting.registration_disabled_message
        redirect_to new_user_registration_path
      else
        raise "Registration failed (#{result.code}): #{result.errors.join(', ')}"
      end
    end

    # --- Bot trap (BotTrapProtected) -----------------------------------------
    # Both branches deliberately differ; the reasoning is in the concern.

    # Imitates the page a real sign-up produces, down to the flash. Anything
    # else (a blank page, a different notice) tells the sender that this address
    # tripped something.
    #
    # WHICH of Devise's two messages applies is DERIVED, not copied: with a
    # grace period the fresh account is active_for_authentication? and Devise
    # says :signed_up, without one it says :signed_up_but_unconfirmed. Hard-
    # coding one would start lying the day allow_unconfirmed_access_for changes,
    # and lying is the whole failure mode here. Pinned by the bot-trap spec,
    # which compares this response against a REAL registration rather than
    # against a second copy of this rule.
    def bot_trap_pretend_success
      grace_period = User.allow_unconfirmed_access_for.to_i.positive?
      set_flash_message! :notice, grace_period ? :signed_up : :signed_up_but_unconfirmed
      # Status AND target mimic the real thing (both were working bot
      # fingerprints, caught by the mimicry spec): Devise answers a POST with
      # 303, and a real signup with a grace period lands on its fresh
      # organisation -- so this one lands on an organisation that could be
      # fresh. Without a grace period Devise's inactive path goes to root.
      # root_path via the localized helper, see the note in BotTrapProtected: main_app
      # would answer "/" while the real inactive path answers "/de".
      target = grace_period ? main_app.organisation_root_path(SecureRandom.uuid) : root_path
      redirect_to target, status: :see_other
    end

    # without_tenant because this runs BEFORE the action, outside the block
    # that establishes it; the invitation is what the :new template expects.
    def bot_trap_reject(_reason)
      ActsAsTenant.without_tenant do
        @invitation = invitation_from_token
        reject_signup('flash.bot_trap.rejected')
      end
    end

    # The one shape every pre-create rejection shares: rebuild the resource
    # from the submitted params so the entered name and address survive, and
    # re-render the sign-up template explicitly with the sessionless layout
    # (determine_layout only picks it for action_name 'new').
    #
    # Returns true explicitly so the `reject_signup(...) and return` guards halt
    # on the RETURN VALUE, not on render happening to hand back a truthy body:
    # appending any statement here that evaluated to nil (a guarded logger call)
    # would otherwise silently disarm all three guards and fall through to super.
    def reject_signup(alert_key)
      self.resource = resource_class.new(sign_up_params)
      clean_up_passwords(resource)
      flash.now[:alert] = t(alert_key)
      render :new, layout: 'application_auth', status: :unprocessable_entity
      true
    end

    # Registration-closed gate, pulled ahead of the bot trap (see the
    # before_action declaration). Sets @invitation so #create reuses it.
    def ensure_registration_allowed
      ActsAsTenant.without_tenant do
        @invitation = invitation_from_token
        return if SystemSetting.allow_registration? || @invitation

        flash[:alert] = SystemSetting.registration_disabled_message
        redirect_to new_user_registration_path
      end
    end

    # The submitted user hash, guarded to an ActionController::Parameters. The
    # sign-up form's `user` key is attacker-controlled SHAPE: `user=x` arrives as
    # a String and `user[]=x` as an Array, and params.dig(resource_name, …) then
    # raises (String has no #dig; Array#dig wants an Integer) BEFORE any guard
    # runs -- an unauthenticated 500 on the public form. Every non-Devise read
    # of the user hash goes through here so that shape can never reach #dig,
    # controller AND view: reject_signup re-renders :new, which prefills its
    # fields from the same submitted params and would 500 in the template
    # otherwise (that is where the array-shape crash actually surfaced).
    # (sign_up_params is Devise's own, already guarded, and stays as it is.)
    helper_method :user_form_params
    def user_form_params
      raw = params[resource_name]
      raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new
    end

    # A single SUB-key of the user hash, guaranteed scalar. user_form_params only
    # tames the top level; the values under it are still attacker-shaped:
    # user[terms_accepted][]=x arrives as an Array, and
    # ActiveModel::Type::Boolean.cast(["x"]) is true -- so an array value would
    # satisfy the consent gate, and an array/hash organisation_name would be
    # stored as its inspect string. A real form field is always scalar; a Hash,
    # Parameters or Array value collapses to nil. A key that is MEANT to be
    # nested reads user_form_params directly and is not routed here.
    helper_method :user_form_scalar
    def user_form_scalar(key)
      value = user_form_params[key]
      value.is_a?(ActionController::Parameters) || value.is_a?(Hash) || value.is_a?(Array) ? nil : value
    end

    # The invitation referenced by the token param, whatever its state — this is
    # what opens a CLOSED registration, deliberately including expired and
    # already-accepted ones (unchanged behaviour).
    #
    # The blank guard is load-bearing: invitations.token is nullable, so a bare
    # find_by(token: nil) can match an invitation whose token was never
    # generated. Such a record would have opened a closed registration for
    # anyone and prefilled a stranger's address into the form. The create path
    # always had this guard; new did not.
    def signup_hosted_elsewhere?
      Rails.application.config.x.signup_location.elsewhere?
    end

    def hosted_signup_url
      Rails.application.config.x.signup_location.url
    end

    # The sign-up form with an invitation token opens in the language of the
    # invitation unless the person chose one (ApplicationController#request_locale).
    # The token of the address for the form, the hidden field for its POST: this
    # controller reads its form anyway. Read as #invitation_from_token reads it
    # (#sent_token), so the page that shows an invitation opens in its language,
    # however the token was spelled.
    def invitation_default_locale
      Invitation.locale_for_token(sent_token)
    end

    # The token of the request as a text: to_s guards the shape, delete("\0") the
    # content (see #invitation_from_token, which finds the invitation by it).
    def sent_token
      params[:token].to_s.delete("\0")
    end

    def invitation_from_token
      # Memoised per request: ensure_registration_allowed, #create, bot_trap_reject
      # and valid_invitation each ask for it, so without this a single registration
      # POST ran the same Invitation lookup three times. The memo lives in
      # @invitation (NOT @invitation_from_token) on purpose: it is the raw token
      # record the :new template prefills from and the callers already assign it by
      # that name. valid_invitation keeps its own memo for the redeemable decision
      # across the accept flow.
      # rubocop:disable Naming/MemoizedInstanceVariableName
      return @invitation if defined?(@invitation)

      # to_s guards the SHAPE, not just presence: token[a]=1 arrives as a hash,
      # passes blank?, and find_by(token: {...}) raises TypeError (can't cast
      # Parameters) -- a 500 on GET /users/sign_up, which the registrations/ip
      # throttle (post-only) does not cover. A hash/array token stringifies to
      # something that simply matches no invitation.
      #
      # delete("\0") guards the CONTENT: "\0".blank? is false, but the pg adapter
      # refuses to bind a string with a null byte ("string contains null byte",
      # an ArgumentError), so ?token=%00 would 500 the public form -- and on a
      # CLOSED instance it 500s inside ensure_registration_allowed, BEFORE the bot
      # trap runs. Stripping NUL leaves a value that simply matches no invitation.
      token = sent_token
      @invitation = token.blank? ? nil : Invitation.find_by(token: token)
      # rubocop:enable Naming/MemoizedInstanceVariableName
    end

    # The invitation this signup may actually REDEEM: present, still in its
    # 3-day TTL (out_of_date?, an `expired?` never existed on the model), not
    # yet accepted and, sent for conversations, with a period that still runs in
    # one of them (Invitation#acceptable?). Memoised because the flow asks three times — build_resource
    # for the confirmation skip, then the organisation attachment, then the
    # acceptance stamp — and the last call happens after accepted_at was
    # written, where a fresh lookup would answer nil.
    def valid_invitation
      return @valid_invitation if defined?(@valid_invitation)

      invitation = invitation_from_token
      @valid_invitation =
        (invitation if invitation&.acceptable?)
    end

    # Reads the raw consent checkbox from the sign-up form. `terms_accepted` is not
    # a User attribute, so it is checked directly on the params rather than through
    # the resource / strong parameters.
    def terms_accepted?
      ActiveModel::Type::Boolean.new.cast(user_form_scalar(:terms_accepted))
    end

    # The account's password tab (GET /users/edit/password). Its form PUTs to #update
    # like the profile form; ACCOUNT_TABS names which tab a refused form returns to.
    def edit_password
      render :edit_password
    end

    def determine_layout
      # Werkstatt split screen (design handoff 3b) for the sign-up form; the
      # create branch covers Devise's own re-render on validation errors.
      # registration_disabled keeps application_sessionless via its explicit
      # render in #new.
      if devise_controller? && resource_name == :user && %w[new create].include?(action_name)
        'application_auth'
      else
        'application'
      end
    end

    protected

    # A refused update re-renders the tab the form came from. Devise answers a
    # refused #update with `respond_with resource`, which renders :edit, the profile
    # tab: a refused password change would come back with the password fields gone.
    # The form names its tab in account_tab; anything else is the profile.
    def refused_password_tab_update?
      action_name == 'update' && params[:account_tab] == PASSWORD_TAB
    end

    def respond_with(*args, **options, &)
      options = options.merge(render: { action: :edit_password }) if refused_password_tab_update?
      super
    end

    # Builds the account the sign-up FORM shows: #new, and the form a refusal
    # renders again. No account is saved from here: a self-registration is written
    # by Actors::CreateSignup, a sign-up with an invitation token by
    # Actors::AcceptInvitation, and each of them builds its own.
    #
    # With a redeemable invitation the form shows the invited address, whatever
    # was sent: the token proves ONE mailbox, and the actor registers exactly
    # that address (without a confirmation mail, see its #create_user).
    #
    # The account also starts in the language its form was shown in
    # (ApplicationController#request_locale: a public page address or ?locale=,
    # then the last one this session chose, then the browser's Accept-Language,
    # then German). The column defaults to German, so an English visitor would
    # otherwise read English up to the button and German from the first page
    # after it. That includes invitees whose browser asks for English (decided
    # 14.09.2026 in the review of #816); the profile setting changes it later.
    def build_resource(hash = {})
      super
      resource.email = valid_invitation.email if valid_invitation
      resource.language_preference = I18n.locale.to_s
    end

    def configure_permitted_parameters
      devise_parameter_sanitizer.permit(:sign_up, keys: %i[first_name last_name])
      # No avatar keys here: the profile picture has a form of its own on the
      # profile tab (#update_display), which does not sit behind the
      # current-password gate of update_with_password (user decision 04.09.2026).
      devise_parameter_sanitizer.permit(:account_update, keys: %i[first_name last_name])
    end
  end
end
