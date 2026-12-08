# frozen_string_literal: true

# app/services/actors/accept_invitation.rb
#
# Accepts an organisation invitation: validates the invitation state, registers
# the invited person if they have no account yet, marks the invitation accepted,
# adds them to the organisation as a member with a role and records the activities.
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
# Four things the actor does itself, because the two doors arrive differently:
#
# * The tenant. One door sets the invitation's organisation, the other lifts the
#   tenant. The actor sets the organisation over the whole transaction, commit
#   callbacks of the membership included (they run after #perform).
# * The lock. It locks the invitation row and reads the state
#   under it. Two acceptances at once wait for each other, and the second one is
#   refused as "already accepted" instead of running into the unique index.
# * The role, decided under the lock (#decide_role): the invitation's while an
#   invitation may carry it, else the organisation's default role while an
#   invitation may carry that, else none. Role#grantable_by_invitation? is the
#   rule; the form and the models refuse at the front, this is the net behind
#   them, for a role that lost its place after the invitation was sent.
# * The activities ("invitation accepted" with the role that was invited and
#   the one that was given, "role assigned", and "registered" for an account
#   this call created), inside the transaction: a refused acceptance records
#   nothing.
#
# #created_user? tells the caller whether THIS call registered the account; that
# is the only user a caller may sign in.
#
# An invitation sent for conversations (ConversationInvitation, P8 of the
# conversations plan) does two things more:
#
# * Its fallback role is the guest role (Role.guest_for), never the default
#   role: a customer invited into a conversation must not arrive with the
#   rights of a member because the named role went away. A guest takes no
#   seat: the role is not billable, and the membership is created with it.
# * The person joins those conversations (Conversations::JoinByInvitation),
#   in this transaction; the open pages are told after the commit. An
#   account that is already an active member of the organisation joins them
#   too and keeps its membership and its role (the inviter could not see that
#   the address had one). A deactivated member is refused: an invitation does
#   not undo a deactivation.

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
      @kept_membership = false
      @role_fallback = false
      @invitation = invitation
      @current_user = current_user
      @password = password
      @password_confirmation = password_confirmation
      @first_name = first_name if first_name.is_a?(String)
      @last_name = last_name if last_name.is_a?(String)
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
      # A caller may own an outer transaction. A refused join must also roll
      # back registration, membership and the invitation's accepted_at there.
      ApplicationRecord.transaction(requires_new: true) { accept_under_lock }
    end

    private

    def accept_under_lock
      # Membership removal takes the shared account lock before revoking invitations.
      # Taking it exclusively here also serializes distinct invites for the same account.
      PersonalDataErasure.lock_account(@current_user.id) if @current_user && @invitation.conversation_only?
      lock_invitation
      # One moment for the check and the stamp: making an account takes time, and the
      # conversations joined are those whose period ran at accepted_at. An invitation
      # sent for conversations none of whose periods runs then is refused with the
      # sentence the join says for it (Conversations::JoinByInvitation).
      @accepted_at = Time.current
      raise ActorError, 'invitation_already_accepted' if @invitation.accepted?
      raise ActorError, 'invitation_out_of_date' if @invitation.out_of_date?(at: @accepted_at)
      raise ActorError, I18n.t('flash.accept_invitations.invalid_invitation') unless @invitation.acceptable?(at: @accepted_at)

      if user.nil?
        create_user
      elsif user != @current_user
        raise ActorError.new('invitation_requires_sign_in', code: :invitation_requires_sign_in)
      end
      record_terms_acceptance
      accept_invitation
      membership = Membership.lock.find_by(user_id: @user.id, organisation_id: @invitation.organisation_id) if @invitation.conversation_only?
      if membership
        keep_existing_membership(membership)
      else
        decide_role
        create_membership
      end
      @joined = Conversations::JoinByInvitation.call(invitation: @invitation, user: @user) if @invitation.conversation_only?
      track_activities
      # Named only now, after the last step: a step that fails takes the account
      # back with the transaction, and a caller must not be handed a row that no
      # longer exists. (The record itself cannot be asked: under a savepoint it
      # keeps saying "persisted" after the rollback.)
      @created_user = @new_account
    end

    # After the commit: the pages that show a conversation the person joined
    # learn that an entry was written (a stamp and nothing else), as after a post.
    def enqueue_jobs
      organisation = @invitation.organisation
      Array(@joined).each do |conversation, position|
        conversation_id = conversation.id
        enqueue_after_commit do
          Conversations::LiveSignal.call(conversation_id: conversation_id, position: position, organisation: organisation)
        end
      end
    end

    def keep_existing_membership(membership)
      raise ActorError, I18n.t('flash.accept_invitations.membership_inactive') unless membership.active?

      @kept_membership = true
    end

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

    # The role this acceptance gives, read now and under the lock, never from
    # what the form once showed. A named role is looked up inside the
    # invitation's organisation (the tenant of this call): the id of a role of
    # another organisation, or of none, names nothing.
    def decide_role
      @role = grantable(named_role)
      @role ||= grantable(fallback_role)
      # A fallback: the named role is not the one given, or nothing could be given.
      @role_fallback = @invitation.role_id.present? ? @role&.id != @invitation.role_id : @role.nil?
    end

    # Into the organisation: its default role. Into a conversation: the guest role.
    # A custom role that holds the reserved name is refused, never given.
    def fallback_role
      return @invitation.organisation.find_or_create_default_role unless @invitation.conversation_only?

      Role.guest_for(@invitation.organisation)
    rescue Role::GuestTitleTaken
      raise ActorError.new(I18n.t('flash.accept_invitations.guest_role_taken'), code: :guest_role_taken)
    end

    def named_role
      Role.find_by(id: @invitation.role_id) if @invitation.role_id
    end

    def grantable(role)
      role if role&.grantable_by_invitation?
    end

    # One write: the membership is created with its role, or on purpose without
    # one (`role_decided`), so the model does not fill in a default role this
    # acceptance just refused, and the seat history sees one state.
    def create_membership
      Membership.create!(
        user: @user,
        organisation: @invitation.organisation,
        role: @role,
        role_decided: true,
        active: true
      )
    end

    def accept_invitation
      @invitation.update!(accepted_at: @accepted_at)
    end

    # The organisation is named on purpose: without it UserActivity takes the
    # account's first organisation, which for somebody who already belongs
    # elsewhere is another one.
    def track_activities
      organisation = @invitation.organisation
      @user.track_invitation_accepted(organisation: organisation, invited_role_id: @invitation.role_id,
                                      granted_role_id: @role&.id, role_fallback: @role_fallback,
                                      membership_retained: @kept_membership)
      @user.track_role_assignment(@role, assigned_by: role_assigner, organisation: organisation) if @role
      @user.track_registration(request: @request, organisation: organisation) if @new_account
    end

    # The inviter assigned the role only when it is the one they named.
    def role_assigner
      @invitation.inviter if @role.id == @invitation.role_id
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
      account.errors.add(:first_name, :blank) if account.first_name.blank?
      account.errors.add(:last_name, :blank) if account.last_name.blank?
      if account.errors.any? || !account.save
        @unsaved_user = account
        raise ActiveRecord::RecordInvalid, account
      end
      @new_account = @user = account
    end

    # Both invitation forms require a name for a new account. Without a language
    # the column default applies.
    def new_account_attributes
      {
        email: @invitation.email, password: @password, password_confirmation: @password_confirmation,
        first_name: @first_name, last_name: @last_name, language_preference: @language.presence
      }.compact
    end
  end
end
