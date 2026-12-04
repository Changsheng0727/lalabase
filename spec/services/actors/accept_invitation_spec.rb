# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Actors::AcceptInvitation, :ci_guard, type: :service do
  let(:organisation) { create(:organisation) }
  let(:inviter) { create(:user) }

  before do
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: inviter, organisation: organisation)
  end

  describe '#call' do
    context 'happy path: existing user, signed in as that account, accepts valid invitation' do
      let(:existing_user) { create(:user) }
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: existing_user.email,
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      it 'accepts the invitation and creates a membership' do
        result = described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(result).to be_success
        expect(invitation.reload.accepted_at).to be_present
        expect(Membership.exists?(user: existing_user, organisation: organisation)).to be true
      end

      it 'assigns the member role' do
        described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        membership = Membership.find_by(user: existing_user, organisation: organisation)
        expect(membership.role).to be_present
      end

      it 'does not create a new user' do
        existing_user # force creation before counting
        expect do
          described_class.new(
            invitation: invitation,
            current_user: existing_user
          ).call
        end.not_to change(User, :count)
      end
    end

    # Account takeover guard (26.09.2026): the actor itself refuses to attach an
    # existing account unless the caller is signed in as exactly that account,
    # whatever the controller in front of it does. A password is no substitute:
    # this door has neither Devise lockable nor the sign-in throttle.
    context 'security: existing account without a matching current_user' do
      let(:existing_user) { create(:user, email: 'victim@example.com') }
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: existing_user.email,
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      shared_examples 'refuses to attach the existing account' do
        it 'fails with invitation_requires_sign_in and changes nothing' do
          result = described_class.new(
            invitation: invitation,
            password: 'attackerPicked1!',
            password_confirmation: 'attackerPicked1!',
            current_user: signed_in_as
          ).call

          expect(result).not_to be_success
          expect(result.errors).to eq(['invitation_requires_sign_in'])
          expect(result.code).to eq(:invitation_requires_sign_in)
          expect(invitation.reload.accepted_at).to be_nil
          expect(Membership.exists?(user: existing_user, organisation: organisation)).to be(false)
        end
      end

      context 'when nobody is signed in' do
        let(:signed_in_as) { nil }

        it_behaves_like 'refuses to attach the existing account'
      end

      context 'when signed in as another account' do
        let(:signed_in_as) { create(:user) }

        it_behaves_like 'refuses to attach the existing account'
      end

      it 'finds the account whatever the case of the invitation address' do
        invitation.update_column(:email, 'Victim@Example.COM')

        result = described_class.new(invitation: invitation, current_user: nil).call

        expect(result.errors).to eq(['invitation_requires_sign_in'])
        expect(User.where('LOWER(email) = ?', 'victim@example.com').count).to eq(1)
      end

      # The owner's REAL password must not open this door either: a password
      # check here would have neither Devise lockable nor the sign-in throttle.
      it 'refuses even with the account owner\'s correct password' do
        existing_user.update!(password: 'victimsOwnPass1!', password_confirmation: 'victimsOwnPass1!')

        result = described_class.new(
          invitation: invitation,
          password: 'victimsOwnPass1!',
          password_confirmation: 'victimsOwnPass1!',
          current_user: nil
        ).call

        expect(result.errors).to eq(['invitation_requires_sign_in'])
        expect(Membership.exists?(user: existing_user, organisation: organisation)).to be(false)
      end

      it 'finds the account despite surrounding whitespace in the invitation address' do
        invitation.update_column(:email, "  #{existing_user.email}\t")

        result = described_class.new(invitation: invitation, current_user: nil).call

        expect(result.errors).to eq(['invitation_requires_sign_in'])
        expect(User.where('LOWER(email) = ?', 'victim@example.com').count).to eq(1)
      end

      it 'reports that it created no user when the account owner accepts' do
        actor = described_class.new(invitation: invitation, current_user: existing_user)

        expect(actor.call).to be_success
        expect(actor.created_user?).to be(false)
        expect(actor.created_user).to be_nil
      end
    end

    # current_user: has no default on purpose: a caller that forgets it must
    # fail loudly instead of silently running as "nobody signed in".
    it 'requires current_user: as a keyword' do
      invitation = create(:invitation, organisation: organisation, inviter: inviter, sent_at: 1.hour.ago)

      expect { described_class.new(invitation: invitation) }
        .to raise_error(ArgumentError, /current_user/)
    end

    context 'happy path: new user accepts valid invitation' do
      let(:new_email) { 'new_user@example.com' }
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: new_email,
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      it 'creates a new user and membership' do
        result = described_class.new(
          invitation: invitation,
          first_name: 'Otto', last_name: 'Neuling',
          password: 'securePassword1!',
          password_confirmation: 'securePassword1!',
          current_user: nil
        ).call

        expect(result).to be_success
        new_user = User.find_by(email: new_email)
        expect(new_user).to be_present
        expect(Membership.exists?(user: new_user, organisation: organisation)).to be true
        expect(invitation.reload.accepted_at).to be_present
      end

      it 'reports the user it created, so only that one may be signed in' do
        actor = described_class.new(
          invitation: invitation,
          first_name: 'Otto', last_name: 'Neuling',
          password: 'securePassword1!',
          password_confirmation: 'securePassword1!',
          current_user: nil
        )

        expect(actor.call).to be_success
        expect(actor.created_user?).to be(true)
        expect(actor.created_user).to eq(User.find_by(email: new_email))
      end

      it 'reports no created user when the creation fails' do
        actor = described_class.new(
          invitation: invitation,
          first_name: 'Otto', last_name: 'Neuling',
          password: 'securePassword1!',
          password_confirmation: 'different456',
          current_user: nil
        )

        expect(actor.call).not_to be_success
        expect(actor.created_user?).to be(false)
      end

      it 'creates exactly one user and one membership' do
        expect do
          described_class.new(
            invitation: invitation,
            first_name: 'Otto', last_name: 'Neuling',
            password: 'securePassword1!',
            password_confirmation: 'securePassword1!',
            current_user: nil
          ).call
        end.to change(User, :count).by(1)
                                   .and change(Membership, :count).by(1)
      end
    end

    context 'terms acceptance timestamp (GDPR proof)' do
      it 'stamps terms_accepted_at when creating a new invited user' do
        invitation = create(:invitation,
                            organisation: organisation,
                            email: 'fresh_invitee@example.com',
                            inviter: inviter,
                            sent_at: 1.hour.ago)

        described_class.new(
          invitation: invitation,
          first_name: 'Otto', last_name: 'Neuling',
          password: 'securePassword1!',
          password_confirmation: 'securePassword1!',
          current_user: nil
        ).call

        expect(User.find_by(email: 'fresh_invitee@example.com').terms_accepted_at).to be_present
      end

      it 'preserves an existing acceptance timestamp for an already-registered user' do
        original_time = 3.days.ago
        existing_user = create(:user, terms_accepted_at: original_time)
        invitation = create(:invitation,
                            organisation: organisation,
                            email: existing_user.email,
                            inviter: inviter,
                            sent_at: 1.hour.ago)

        described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(existing_user.reload.terms_accepted_at).to be_within(1.second).of(original_time)
      end

      it 'stamps terms_accepted_at for an existing user who never accepted before' do
        existing_user = create(:user, terms_accepted_at: nil)
        invitation = create(:invitation,
                            organisation: organisation,
                            email: existing_user.email,
                            inviter: inviter,
                            sent_at: 1.hour.ago)

        described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(existing_user.reload.terms_accepted_at).to be_present
      end
    end

    context 'edge case: invitation already accepted' do
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: 'someone@example.com',
               inviter: inviter,
               sent_at: 1.hour.ago,
               accepted_at: 30.minutes.ago)
      end

      it 'returns failure with invitation_already_accepted error' do
        result = described_class.new(
          invitation: invitation,
          password: 'irrelevant',
          password_confirmation: 'irrelevant',
          current_user: nil
        ).call

        expect(result).not_to be_success
        expect(result.errors).to include('invitation_already_accepted')
      end

      it 'does not create a membership' do
        expect do
          described_class.new(
            invitation: invitation,
            password: 'irrelevant',
            password_confirmation: 'irrelevant',
            current_user: nil
          ).call
        end.not_to change(Membership, :count)
      end
    end

    context 'edge case: invitation expired (out_of_date)' do
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: 'someone@example.com',
               inviter: inviter,
               sent_at: 4.days.ago)
      end

      it 'returns failure with invitation_out_of_date error' do
        result = described_class.new(
          invitation: invitation,
          password: 'irrelevant',
          password_confirmation: 'irrelevant',
          current_user: nil
        ).call

        expect(result).not_to be_success
        expect(result.errors).to include('invitation_out_of_date')
      end

      it 'does not create a membership' do
        expect do
          described_class.new(
            invitation: invitation,
            password: 'irrelevant',
            password_confirmation: 'irrelevant',
            current_user: nil
          ).call
        end.not_to change(Membership, :count)
      end

      it 'does not modify the invitation' do
        described_class.new(
          invitation: invitation,
          password: 'irrelevant',
          password_confirmation: 'irrelevant',
          current_user: nil
        ).call

        expect(invitation.reload.accepted_at).to be_nil
      end
    end

    context 'edge case: new user with mismatched passwords' do
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: 'new_user@example.com',
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      it 'returns failure and does not create user or membership' do
        result = described_class.new(
          invitation: invitation,
          first_name: 'Otto', last_name: 'Neuling',
          password: 'password123',
          password_confirmation: 'different456',
          current_user: nil
        ).call

        expect(result).not_to be_success
        expect(result.errors).to be_present
        expect(User.exists?(email: 'new_user@example.com')).to be false
        expect(invitation.reload.accepted_at).to be_nil
      end
    end

    context 'edge case: new user with blank password' do
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: 'new_user@example.com',
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      it 'returns failure' do
        result = described_class.new(
          invitation: invitation,
          first_name: 'Otto', last_name: 'Neuling',
          password: '',
          password_confirmation: '',
          current_user: nil
        ).call

        expect(result).not_to be_success
        expect(User.exists?(email: 'new_user@example.com')).to be false
      end
    end

    context 'edge case: user already has membership in organisation' do
      let(:existing_user) { create(:user) }
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: existing_user.email,
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      before do
        create(:membership, user: existing_user, organisation: organisation)
      end

      it 'returns failure due to uniqueness constraint' do
        result = described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(result).not_to be_success
        expect(result.errors).to be_present
      end

      it 'does not mark the invitation as accepted (transaction rollback)' do
        described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(invitation.reload.accepted_at).to be_nil
      end
    end

    context 'edge case: transaction rollback on membership failure' do
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: 'new_user@example.com',
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      it 'rolls back user creation if membership creation fails' do
        # Simulate membership creation failure
        allow(Membership).to receive(:create!).and_raise(
          ActiveRecord::RecordInvalid.new(Membership.new)
        )

        result = described_class.new(
          invitation: invitation,
          first_name: 'Otto', last_name: 'Neuling',
          password: 'securePassword1!',
          password_confirmation: 'securePassword1!',
          current_user: nil
        ).call

        expect(result).not_to be_success
        expect(User.exists?(email: 'new_user@example.com')).to be false
        expect(invitation.reload.accepted_at).to be_nil
      end
    end

    context 'edge case: invitation with sent_at nil' do
      let(:invitation) do
        inv = build(:invitation,
                    organisation: organisation,
                    email: 'someone@example.com',
                    inviter: inviter,
                    sent_at: nil)
        inv.save!(validate: false)
        inv
      end

      it 'fails cleanly as out of date (nil sent_at proves no freshness)' do
        # Behaviour change, on purpose (onboarding S1 hardening): the previous
        # characterization test pinned a CRASH here — Invitation#out_of_date?
        # had no nil-guard and NoMethodError'd. The guard now treats a
        # never-sent invitation as expired, so the actor returns the same
        # domain failure as any stale token instead of blowing up.
        result = described_class.new(
          invitation: invitation,
          password: 'irrelevant',
          password_confirmation: 'irrelevant',
          current_user: nil
        ).call

        expect(result.success?).to be(false)
        expect(result.errors).to include('invitation_out_of_date')
      end
    end

    context 'result object contract' do
      let(:existing_user) { create(:user) }
      let(:invitation) do
        create(:invitation,
               organisation: organisation,
               email: existing_user.email,
               inviter: inviter,
               sent_at: 1.hour.ago)
      end

      it 'returns the invitation as resource on success' do
        result = described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(result.resource).to eq(invitation)
      end

      it 'returns empty errors on success' do
        result = described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(result.errors).to be_empty
      end

      it 'returns the invitation as resource on failure' do
        invitation.update_column(:accepted_at, Time.current)

        result = described_class.new(
          invitation: invitation,
          current_user: existing_user
        ).call

        expect(result.resource).to eq(invitation)
      end
    end

    # Both doors (the acceptance page and the sign-up form with a token) end here,
    # so the actor takes what either of them knows and does every write itself.
    context 'a new account from either invitation form' do
      let(:new_email) { 'new_user@example.com' }
      let(:invitation) do
        create(:invitation, organisation: organisation, email: new_email, inviter: inviter, sent_at: 1.hour.ago)
      end

      def acceptance(**extra)
        described_class.new(invitation: invitation, current_user: nil,
                            **{ first_name: 'Otto', last_name: 'Neuling',
                                password: 'securePassword1!', password_confirmation: 'securePassword1!' }.merge(extra))
      end

      def new_user
        User.find_by(email: new_email)
      end

      it 'gives the account the name and the language it was handed' do
        expect(acceptance(language: 'en').call).to be_success

        expect(new_user).to have_attributes(first_name: 'Otto', last_name: 'Neuling', language_preference: 'en')
      end

      it 'reports blank or non-text names as field errors on the unsaved account' do
        actor = acceptance(first_name: ['Otto'], last_name: '  ')

        expect(actor.call.code).to eq(:validation_failed)
        expect(actor.unsaved_user.errors).to be_of_kind(:first_name, :blank)
        expect(actor.unsaved_user.errors).to be_of_kind(:last_name, :blank)
        expect(new_user).to be_nil
        expect(invitation.reload.accepted_at).to be_nil
      end

      it 'keeps the default language when none is handed over' do
        expect(acceptance.call).to be_success

        expect(new_user.language_preference).to eq('de')
      end

      it 'writes nothing for a language the application does not know' do
        result = acceptance(language: 'fr').call

        expect(result).not_to be_success
        expect(result.code).to eq(:validation_failed)
        expect(new_user).to be_nil
        expect(invitation.reload.accepted_at).to be_nil
      end

      it 'keeps the account it could not save, with its errors, for the form' do
        actor = acceptance(first_name: 'Otto', password_confirmation: 'different456')

        expect(actor.call).not_to be_success
        expect(actor.created_user).to be_nil
        expect(actor.unsaved_user).to be_new_record
        expect(actor.unsaved_user).to have_attributes(email: new_email, first_name: 'Otto')
        expect(actor.unsaved_user.errors).to be_of_kind(:password_confirmation, :confirmation)
      end

      it 'names no unsaved account after a success' do
        actor = acceptance

        expect(actor.call).to be_success
        expect(actor.unsaved_user).to be_nil
      end

      # The account was saved, then the membership failed and the transaction took
      # the account back. A caller that asked created_user? would sign in a row
      # that does not exist.
      it 'names no created account when a later step rolls the account back' do
        allow_any_instance_of(Membership).to receive(:valid?).and_return(false)
        actor = acceptance

        expect(actor.call).not_to be_success
        expect(User.exists?(email: new_email)).to be(false)
        expect(actor.created_user?).to be(false)
        expect(actor.created_user).to be_nil
      end
    end

    context 'an existing account' do
      let(:existing_user) do
        create(:user, first_name: 'Olga', last_name: 'Alt', language_preference: 'de', password: 'theirOwnPass1!')
      end
      let(:invitation) do
        create(:invitation, organisation: organisation, email: existing_user.email, inviter: inviter,
                            sent_at: 1.hour.ago)
      end

      # The form of another door may send a name, a language and a password. None of
      # them belongs to an account that already exists.
      it 'keeps its name, its language and its password, whatever the caller hands over' do
        result = described_class.new(invitation: invitation, current_user: existing_user,
                                     first_name: 'Otto', last_name: 'Neuling', language: 'en',
                                     password: 'somebodyElse1!', password_confirmation: 'somebodyElse1!').call

        expect(result).to be_success
        expect(existing_user.reload).to have_attributes(first_name: 'Olga', last_name: 'Alt',
                                                        language_preference: 'de')
        expect(existing_user.valid_password?('theirOwnPass1!')).to be(true)
      end
    end

    context 'the activities' do
      let(:request) do
        double('request', remote_ip: '192.0.2.7', user_agent: 'Spec/1.0', session: double('session', id: 'sid-1'))
      end

      def activities_of(user)
        UserActivity.where(user_id: user.id).pluck(:action, :organisation_id)
      end

      it 'records "invitation accepted" and "registered" for an account it creates' do
        invitation = create(:invitation, organisation: organisation, email: 'new_user@example.com',
                                         inviter: inviter, sent_at: 1.hour.ago)

        result = described_class.new(invitation: invitation, current_user: nil, request: request,
                                     first_name: 'Otto', last_name: 'Neuling',
                                     password: 'securePassword1!', password_confirmation: 'securePassword1!').call

        expect(result).to be_success
        user = User.find_by(email: 'new_user@example.com')
        expect(activities_of(user)).to contain_exactly(['invitation_accepted', organisation.id],
                                                       ['registered', organisation.id],
                                                       ['role_assigned', organisation.id])
        registered = UserActivity.find_by(user_id: user.id, action: 'registered')
        expect(registered).to have_attributes(ip_address: '192.0.2.7', user_agent: 'Spec/1.0', session_id: 'sid-1')
      end

      # UserActivity falls back to the account's first organisation when none is named.
      # For somebody who already belongs elsewhere that would be the wrong one.
      it 'records "invitation accepted" and the role, no "registered", for an existing account, in the inviting organisation' do
        elsewhere = create(:organisation)
        existing_user = create(:user)
        create(:membership, user: existing_user, organisation: elsewhere,
                            role: ActsAsTenant.with_tenant(elsewhere) { create(:role, organisation: elsewhere) })
        invitation = create(:invitation, organisation: organisation, email: existing_user.email,
                                         inviter: inviter, sent_at: 1.hour.ago)

        expect(described_class.new(invitation: invitation, current_user: existing_user, request: request).call)
          .to be_success

        expect(activities_of(existing_user)).to contain_exactly(['invitation_accepted', organisation.id],
                                                                ['role_assigned', organisation.id])
      end

      it 'records nothing when the acceptance fails' do
        invitation = create(:invitation, organisation: organisation, email: 'new_user@example.com',
                                         inviter: inviter, sent_at: 1.hour.ago)

        expect do
          described_class.new(invitation: invitation, current_user: nil, request: request,
                              first_name: 'Otto', last_name: 'Neuling',
                              password: 'securePassword1!', password_confirmation: 'different456').call
        end.not_to change(UserActivity, :count)
      end
    end

    # The two doors arrive with different tenants (one sets the organisation, one
    # lifts the tenant), and the callbacks of the membership run on commit, after
    # #perform. So the actor sets the tenant itself, over the whole transaction.
    context 'the tenant' do
      let(:existing_user) { create(:user) }
      let(:invitation) do
        create(:invitation, organisation: organisation, email: existing_user.email, inviter: inviter,
                            sent_at: 1.hour.ago)
      end

      def membership_role
        ActsAsTenant.without_tenant { Membership.find_by!(user: existing_user, organisation: organisation).role }
      end

      it 'accepts when the caller set no tenant' do
        invitation
        ActsAsTenant.current_tenant = nil

        result = described_class.new(invitation: invitation, current_user: existing_user).call

        expect(result).to be_success
        expect(membership_role.organisation_id).to eq(organisation.id)
      end

      it 'holds the tenant while the commit callbacks of the membership run' do
        invitation
        ActsAsTenant.current_tenant = nil
        seen = []
        allow_any_instance_of(Membership).to receive(:record_seat_transition) { seen << ActsAsTenant.current_tenant }

        described_class.new(invitation: invitation, current_user: existing_user).call

        expect(seen).to eq([organisation])
      end

      it 'writes into the inviting organisation when the caller stands in another one' do
        invitation
        other = create(:organisation)
        ActsAsTenant.current_tenant = other

        result = described_class.new(invitation: invitation, current_user: existing_user).call

        expect(result).to be_success
        expect(membership_role.organisation_id).to eq(organisation.id)
        expect(ActsAsTenant.without_tenant { Role.where(organisation_id: other.id).count }).to eq(0)
        expect(ActsAsTenant.current_tenant).to eq(other)
      end
    end

    # The state is read again under the lock on the row: a copy loaded before
    # somebody else accepted or withdrew the invitation decides nothing.
    context 'an invitation that changed after the caller loaded it' do
      let(:invitation) do
        create(:invitation, organisation: organisation, email: 'new_user@example.com', inviter: inviter,
                            sent_at: 1.hour.ago)
      end

      def accept(copy)
        described_class.new(invitation: copy, current_user: nil,
                            first_name: 'Otto', last_name: 'Neuling',
                            password: 'securePassword1!', password_confirmation: 'securePassword1!').call
      end

      it 'refuses a copy that was accepted elsewhere meanwhile' do
        stale = Invitation.find(invitation.id)
        invitation.update!(accepted_at: Time.current)

        result = accept(stale)

        expect(result).not_to be_success
        expect(result.errors).to eq(['invitation_already_accepted'])
        expect(User.exists?(email: 'new_user@example.com')).to be(false)
      end

      it 'refuses a copy that ran out meanwhile' do
        stale = Invitation.find(invitation.id)
        invitation.update!(sent_at: 4.days.ago)

        result = accept(stale)

        expect(result.errors).to eq(['invitation_out_of_date'])
        expect(User.exists?(email: 'new_user@example.com')).to be(false)
      end

      it 'refuses cleanly when the invitation was withdrawn meanwhile' do
        stale = Invitation.find(invitation.id)
        invitation.destroy!

        result = accept(stale)

        expect(result).not_to be_success
        expect(result.errors).to eq(['invitation_out_of_date'])
        expect(User.exists?(email: 'new_user@example.com')).to be(false)
        expect(Membership.where(organisation: organisation).count).to eq(1)
      end
    end

    # Which role the acceptance gives, decided under the lock at that moment:
    # the invitation's while an invitation may carry it
    # (Role#grantable_by_invitation?), else the organisation's default role while
    # an invitation may carry that, else none. The form and the model refuse a
    # role with administration power at the front; this is the net behind them.
    context 'the role' do
      let(:invited_email) { 'rolle.neu@example.com' }
      let(:role) { create(:role, organisation: organisation, title: 'Projektleitung') }
      let!(:default_role) { organisation.find_or_create_default_role }
      let(:named_role) { role }
      let(:invitation) do
        create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, role: named_role,
                            sent_at: 1.hour.ago)
      end

      def accept(as: nil)
        described_class.new(invitation: invitation, current_user: as,
                            first_name: 'Otto', last_name: 'Neuling',
                            password: 'securePassword1!', password_confirmation: 'securePassword1!').call
      end

      def invitee
        User.find_by!(email: invited_email)
      end

      def membership
        Membership.find_by!(user: invitee, organisation: organisation)
      end

      def activity(action)
        UserActivity.where(user_id: invitee.id, action: UserActivity::ACTIONS.fetch(action)).sole
      end

      # Past the validations, as a console or an import would write.
      def give_accounts_right(to)
        build(:permission, role: to, category: 'accounts', action: 'manage_users', allowed: true).save!(validate: false)
      end

      it 'has one default role to fall back on, another one than the named role' do
        expect(Role.default_roles).to contain_exactly(default_role)
        expect(default_role).not_to eq(role)
      end

      it 'gives a new account the role of the invitation' do
        expect(accept).to be_success

        expect(membership.role).to eq(role)
      end

      it 'gives an existing account the role of the invitation' do
        account = create(:user, email: invited_email)

        expect(accept(as: account)).to be_success

        expect(membership.role).to eq(role)
      end

      it 'records what was invited and what was given' do
        accept

        expect(activity(:invitation_accepted).metadata).to include(
          'invited_role_id' => role.id, 'granted_role_id' => role.id, 'role_fallback' => false
        )
      end

      # UserActivity falls back to the account's first organisation when none is
      # named: for somebody who already belongs elsewhere, another one.
      it 'records "role assigned" with the inviter, in the inviting organisation' do
        elsewhere = create(:organisation)
        account = create(:user, email: invited_email)
        create(:membership, user: account, organisation: elsewhere,
                            role: ActsAsTenant.with_tenant(elsewhere) { create(:role, organisation: elsewhere) })

        accept(as: account)

        assigned = activity(:role_assigned)
        expect(assigned.organisation_id).to eq(organisation.id)
        expect(assigned.metadata).to include('role_id' => role.id, 'role_name' => 'Projektleitung',
                                             'assigned_by_id' => inviter.id)
      end

      # The invitation stays good when the inviter loses the right to invite.
      it 'gives the role when the inviter is no longer an admin' do
        admin_role = create(:admin_role, organisation: organisation)
        inviters_membership = Membership.find_by!(user: inviter, organisation: organisation)
        inviters_membership.update!(role: admin_role)
        invitation
        inviters_membership.update!(role: default_role)

        expect(accept).to be_success

        expect(membership.role).to eq(role)
      end

      it 'writes the membership once, with its role' do
        invitation

        statements = capture_sql { accept }

        expect(statements.grep(/\AINSERT INTO "memberships"/).size).to eq(1)
        expect(statements.grep(/\AUPDATE "memberships"/)).to be_empty
      end

      context 'when the invitation names no role' do
        let(:named_role) { nil }

        it 'gives the default role, and that is no fallback' do
          expect(accept).to be_success

          expect(membership.role).to eq(default_role)
          expect(activity(:invitation_accepted).metadata).to include(
            'invited_role_id' => nil, 'granted_role_id' => default_role.id, 'role_fallback' => false
          )
        end

        # The inviter chose no role: nobody is named as the one who assigned it.
        it 'records "role assigned" for the default role without a name' do
          accept

          expect(activity(:role_assigned).metadata).to include('role_id' => default_role.id, 'assigned_by_id' => nil)
        end

        it 'writes the membership once' do
          invitation

          statements = capture_sql { accept }

          expect(statements.grep(/\AINSERT INTO "memberships"/).size).to eq(1)
          expect(statements.grep(/\AUPDATE "memberships"/)).to be_empty
        end

        it 'gives no role when an invitation may not carry the default role' do
          give_accounts_right(default_role)

          expect(accept).to be_success

          expect(membership.role_id).to be_nil
          expect(activity(:invitation_accepted).metadata).to include(
            'invited_role_id' => nil, 'granted_role_id' => nil, 'role_fallback' => true
          )
          expect(UserActivity.where(user_id: invitee.id, action: 'role_assigned')).to be_empty
        end

        it 'writes the membership once when it gives no role' do
          give_accounts_right(default_role)

          statements = capture_sql { accept }

          expect(statements.grep(/\AINSERT INTO "memberships"/).size).to eq(1)
          expect(statements.grep(/\AUPDATE "memberships"/)).to be_empty
        end
      end

      context 'when the role lost its place after the invitation was sent' do
        def expect_default_role_as_fallback(invited_id)
          expect(accept).to be_success

          expect(membership.role).to eq(default_role)
          expect(activity(:invitation_accepted).metadata).to include(
            'invited_role_id' => invited_id, 'granted_role_id' => default_role.id, 'role_fallback' => true
          )
          expect(activity(:role_assigned).metadata).to include('role_id' => default_role.id, 'assigned_by_id' => nil)
        end

        # The database empties the invitation's role with the row.
        it 'gives the default role when the role was deleted' do
          invitation
          Role.where(id: role.id).delete_all

          expect(accept).to be_success

          expect(membership.role).to eq(default_role)
          expect(activity(:invitation_accepted).metadata).to include('invited_role_id' => nil, 'role_fallback' => false)
        end

        it 'gives the default role when the invitation names a role of another organisation' do
          elsewhere = create(:organisation)
          foreign_role = ActsAsTenant.with_tenant(elsewhere) { create(:role, organisation: elsewhere) }
          invitation.update_column(:role_id, foreign_role.id)

          expect_default_role_as_fallback(foreign_role.id)
        end

        it 'gives the default role when the invitation names the account admin role' do
          admin_role = create(:admin_role, organisation: organisation)
          invitation.update_column(:role_id, admin_role.id)

          expect_default_role_as_fallback(admin_role.id)
        end

        it 'gives the default role when the role gained a right of the category accounts' do
          invitation
          give_accounts_right(role)

          expect_default_role_as_fallback(role.id)
        end

        it 'gives no role when an invitation may carry neither the named nor the default role' do
          invitation
          give_accounts_right(role)
          give_accounts_right(default_role)

          expect(accept).to be_success

          expect(membership.role_id).to be_nil
          expect(activity(:invitation_accepted).metadata).to include(
            'invited_role_id' => role.id, 'granted_role_id' => nil, 'role_fallback' => true
          )
        end
      end

      # A seat is an active membership with a billable role, and its history is
      # written from the one write of the membership.
      context 'seats' do
        def seat_events
          SeatEvent.where(organisation_id: organisation.id, user_id: invitee.id).map(&:event)
        end

        it 'writes one seat event for a billable role' do
          accept

          expect(seat_events).to eq([Subscriptions::Constants::SEAT_EVENT_ACTIVATED])
        end

        context 'with a role that is not billable' do
          let(:role) { create(:role, organisation: organisation, title: 'Kundenzugang', billable: false) }

          it 'writes no seat event' do
            accept

            expect(membership.role).to eq(role)
            expect(seat_events).to be_empty
          end
        end

        it 'writes no seat event for a membership without a role' do
          invitation
          give_accounts_right(role)
          give_accounts_right(default_role)

          accept

          expect(membership.role_id).to be_nil
          expect(seat_events).to be_empty
        end
      end
    end

    context 'an organisation that stores no default role' do
      let(:bare) { create(:organisation) }
      let(:invitation) do
        ActsAsTenant.with_tenant(bare) do
          create(:invitation, organisation: bare, email: 'erste@example.com', inviter: inviter, sent_at: 1.hour.ago)
        end
      end

      it 'makes the default role and gives it' do
        expect(ActsAsTenant.with_tenant(bare) { Role.count }).to eq(0)

        result = described_class.new(invitation: invitation, current_user: nil,
                                     first_name: 'Otto', last_name: 'Neuling',
                                     password: 'securePassword1!', password_confirmation: 'securePassword1!').call

        expect(result).to be_success
        given = ActsAsTenant.with_tenant(bare) { Membership.find_by!(organisation: bare).role }
        expect(given).to have_attributes(is_default: true, organisation_id: bare.id)
      end
    end
  end
end
