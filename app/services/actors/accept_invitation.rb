# frozen_string_literal: true

# app/services/actors/accept_invitation.rb
#
# Accepts an organisation invitation: validates the invitation state, registers
# the invited person if they have no account yet, marks the invitation accepted,
# adds them to the organisation as a member and records the activities.
#
# The ONE place that joins somebody to an organisation by invitation. Both
# doors end here: the acceptance page (Organisations::AcceptInvitationsController)
# and the sign-up form with a token (Users::RegistrationsController#create). Until
# the second one came through this actor too, it wrote the membership by a path
# of its own, outside any transaction (an account without an organisation was
# possible), and the first one recorded no activity.
#
# The password is ONLY used to create a new account. It never authenticates an
# existing one: an existing account is accepted solely when `current_user` is
# that very account, i.e. the invitee already signed in through Devise (with
# its lockout and throttle). Anything else fails with
# 'invitation_requires_sign_in'. Until 26.09.2026 an existing account was
# attached (and then signed in by the controller) for any password, which let
# anyone who could invite an address take over its account.
#
# The same holds for the name and the language a form sends: they belong to an
# account this call creates. An existing account is changed in one field only,
# the stamp of the accepted terms, and only while that is empty.
#
# Three things the actor does itself, because the two doors arrive differently:
#
# * The tenant. One door sets the invitation's organisation, the other lifts the
#   tenant. The actor sets the organisation over the whole transaction, commit
#   callbacks of the membership included (they run after #perform).
# * The lock. It takes the lock on the invitation row first and reads the state
#   under it. Two acceptances at once wait for each other, and the second one is
#   refused as "already accepted" instead of running into the unique index.
# * The activities ("invitation accepted", and "registered" for an account this
#   call created), inside the transaction: a refused acceptance records nothing.
#
# #created_user? tells the caller whether THIS call registered the account; that
# is the only user a caller may sign in.

module Actors
  class AcceptInvitation < BaseActor
    # first_name, last_name, language: for an account this call creates, else unused.
    # request: whatever UserActivity.track! reads (remote_ip, user_agent, session.id), or nil.
    # Read through AppSessions::RequestFacts: the activity is a note inside the
    # transaction, and a header the database refuses to store (a User-Agent of bytes
    # that are no UTF-8) would otherwise take the whole acceptance back.
    def initialize(invitation:, current_user:, password: nil, password_confirmation: nil,
                   first_name: nil, last_name: nil, language: nil, request: nil)
      super()
      @invitation = invitation
      @current_user = current_user
      @password = password
      @password_confirmation = password_confirmation
      @first_name = first_name
      @last_name = last_name
      @language = language
      @request = AppSessions::RequestFacts.wrap(request)
    end

    def record
      @invitation
    end

    # The account this call registered, or nil. Also nil when a later step failed
    # and the transaction took the account back (see the end of #perform).
    attr_reader :created_user

    # The account this call tried to register and could not save, or nil. It
    # carries the errors a sign-up form shows.
    attr_reader :unsaved_user

    def created_user?
      !@created_user.nil?
    end

    def perform
      lock_invitation
      raise ActorError, 'invitation_already_accepted' if @invitation.accepted?
      raise ActorError, 'invitation_out_of_date' if @invitation.out_of_date?

      if user.nil?
        create_user
      elsif user != @current_user
        raise ActorError.new('invitation_requires_sign_in', code: :invitation_requires_sign_in)
      end
      record_terms_acceptance
      accept_invitation
      create_membership
      track_activities
      # Named only now, after the last step: a step that fails takes the account
      # back with the transaction, and a caller must not be handed a row that no
      # longer exists. (The record itself cannot be asked: under a savepoint it
      # keeps saying "persisted" after the rollback.)
      @created_user = @new_account
    end

    private

    # The organisation of the invitation is the tenant of everything below,
    # whatever the caller set, and until the transaction has committed.
    def with_actor_context(user = nil, &)
      super(user) { ActsAsTenant.with_tenant(@invitation.organisation, &) }
    end

    # Reads the row again and keeps it locked until the transaction ends, so the
    # checks in #perform see what is stored now, not the copy the caller loaded.
    # A row that is gone was withdrawn: the invitation is no longer good.
    def lock_invitation
      @invitation.lock!
    rescue ActiveRecord::RecordNotFound
      raise ActorError, 'invitation_out_of_date'
    end

    # Stamp when the terms were accepted (Art. 13 GDPR proof). Only set it when it
    # is still blank so an existing account keeps its original acceptance time; a
    # freshly created invitee gets stamped here.
    def record_terms_acceptance
      return if user.terms_accepted_at.present?

      user.update!(terms_accepted_at: Time.current)
    end

    def create_membership
      @membership = Membership.create!(
        user: @user,
        organisation: @invitation.organisation,
        active: true
      )
    end

    def accept_invitation
      @invitation.update!(accepted_at: Time.current)
    end

    # The organisation is named on purpose: without it UserActivity takes the
    # account's first organisation, which for somebody who already belongs
    # elsewhere is another one.
    def track_activities
      organisation = @invitation.organisation
      @user.track_invitation_accepted(organisation: organisation)
      @user.track_registration(request: @request, organisation: organisation) if @new_account
    end

    # Normalised the way Devise stores addresses (case_insensitive_keys,
    # strip_whitespace_keys), so a differently cased invitation still finds the
    # existing account and cannot slip past the sign-in requirement.
    def user
      @user ||= User.find_by(email: @invitation.normalized_email)
    end

    # skip_confirmation! runs BEFORE the insert (:confirmable mails from an
    # after_create callback). The invitation token was mailed to exactly this
    # address and is being redeemed right now, so the address is already proven:
    # a second round trip would only cost the invitee a click. The account always
    # gets the invited address, whatever a form sent.
    def create_user
      account = User.new(new_account_attributes)
      account.skip_confirmation!
      unless account.save
        @unsaved_user = account
        raise ActiveRecord::RecordInvalid, account
      end
      @new_account = @user = account
    end

    # Name and language only when the door knows them: the acceptance page asks
    # for no name, and without a language the column default applies.
    def new_account_attributes
      {
        email: @invitation.email, password: @password, password_confirmation: @password_confirmation,
        first_name: @first_name, last_name: @last_name, language_preference: @language.presence
      }.compact
    end
  end
end
