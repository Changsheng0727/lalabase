# frozen_string_literal: true

require 'rails_helper'

# An invitation is accepted through two addresses: the acceptance page
# (/org/:id/accept_invitation) and the sign-up form with a token (/users/sign_up?token=).
# Both end in Actors::AcceptInvitation, and this table holds them to the same result:
# one membership with the role the invitation names, the stamp on the invitation, the
# same activities, the terms stamp, and nothing half done. Until both went through the actor, the sign-up form joined the
# organisation by a path of its own, outside any transaction, and the acceptance page
# wrote no activity at all.
#
# A new door joins the table `doors`, and the last example fails until it does.
RSpec.describe 'Invitation acceptance: every door gives the same', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:inviter) { create(:user) }
  let(:invited_email) { 'otto.neu@example.com' }
  let(:password) { 'securePassword1!' }
  let(:role) { ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Projektleitung') } }
  let(:invitation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, role: role,
                          sent_at: 1.hour.ago)
    end
  end

  before { ActsAsTenant.with_tenant(organisation) { create(:membership, user: inviter, organisation: organisation) } }

  def accept_on_the_page(password: self.password, confirmation: password, headers: {}, **names)
    patch organisation_accept_invitation_path(organisation_id: organisation.id), headers: headers, params: {
      invitation: { token: invitation.token, password: password, password_confirmation: confirmation,
                    first_name: 'Otto', last_name: 'Neuling', terms_accepted: '1' }.merge(names)
    }
  end

  # In German, where the account reads English: the language of the page belongs to
  # an account the acceptance creates, never to one that exists.
  def accept_on_the_page_signed_in
    patch organisation_accept_invitation_path(organisation_id: organisation.id, locale: 'de'),
          params: { invitation: { token: invitation.token, terms_accepted: '1', first_name: 'Otto', last_name: 'Neuling' } }
  end

  def sign_up_with_the_token(password: self.password, headers: {}, **names)
    post user_registration_path, headers: headers, params: {
      token: invitation.token,
      user: { first_name: 'Otto', last_name: 'Neuling', password: password, password_confirmation: password,
              terms_accepted: '1' }.merge(names)
    }.merge(bot_trap_params)
  end

  def invitee
    User.find_by(email: invited_email)
  end

  def memberships_of(user)
    Membership.where(user_id: user.id)
  end

  # Everything an acceptance writes, as counts: accounts, memberships, activities.
  def written_rows
    [User.count, Membership.count, UserActivity.count]
  end

  def activities_of(user, action)
    UserActivity.where(user_id: user.id, action: UserActivity::ACTIONS.fetch(action))
  end

  # door => [what the person does, whether the door creates the account]
  doors = {
    'the acceptance page, new account' => [:accept_on_the_page, true],
    'the acceptance page, existing account signed in' => [:accept_on_the_page_signed_in, false],
    'the sign-up form with a token, new account' => [:sign_up_with_the_token, true]
  }.freeze

  doors.each do |door, (walk, creates_account)|
    describe door do
      let!(:existing_account) do
        next if creates_account

        create(:user, email: invited_email, first_name: 'Olga', last_name: 'Alt', language_preference: 'en',
                      terms_accepted_at: nil)
      end

      before { sign_in existing_account unless creates_account }

      it 'joins the organisation with exactly one active membership and stamps the invitation' do
        expect { send(walk) }.to change(Membership, :count).by(1)

        expect(response).to have_http_status(:redirect)
        expect(memberships_of(invitee).pluck(:organisation_id, :active)).to eq([[organisation.id, true]])
        expect(invitation.reload.accepted_at).to be_within(5.seconds).of(Time.current)
      end

      it 'stamps the acceptance of the terms' do
        send(walk)

        expect(invitee.terms_accepted_at).to be_within(5.seconds).of(Time.current)
      end

      it 'gives the role the invitation names' do
        send(walk)

        expect(memberships_of(invitee).pluck(:role_id)).to eq([role.id])
      end

      it 'gives the default role of the organisation when the invitation names none' do
        invitation.update_column(:role_id, nil)

        send(walk)

        given = ActsAsTenant.without_tenant { Role.find(memberships_of(invitee).sole.role_id) }
        expect(given).to have_attributes(organisation_id: organisation.id, is_default: true)
        expect(given).not_to eq(role)
      end

      it 'writes "role assigned" for the inviting organisation, with the inviter' do
        send(walk)

        assigned = activities_of(invitee, :role_assigned).sole
        expect(assigned.organisation_id).to eq(organisation.id)
        expect(assigned.metadata).to include('role_id' => role.id, 'assigned_by_id' => inviter.id)
      end

      it 'writes "invitation accepted" for the inviting organisation, once' do
        send(walk)

        expect(activities_of(invitee, :invitation_accepted).pluck(:organisation_id)).to eq([organisation.id])
      end

      if creates_account
        it 'saves the first and last names from the form' do
          send(walk)

          expect(invitee).to have_attributes(first_name: 'Otto', last_name: 'Neuling')
        end

        { first_name: ' ', last_name: nil }.each do |field, missing|
          it "shows the error for a missing #{field} and leaves the invitation open" do
            headers = { 'ACCEPT' => 'text/vnd.turbo-stream.html, text/html' }
            expect { send(walk, headers: headers, field => missing) }.not_to(change { written_rows })

            expect(response).to have_http_status(:unprocessable_content)
            expect(response.media_type).to eq('text/html')
            error = ActiveModel::Error.new(User.new, field, :blank)
            page = Nokogiri::HTML(response.body)
            expect(page.text).to include(error.message)
            other_field, value = field == :first_name ? %w[last_name Neuling] : %w[first_name Otto]
            expect(page.at_css(%(input[name$="[#{other_field}]"]))['value']).to eq(value)
            expect(invitation.reload.accepted_at).to be_nil
          end
        end

        it 'writes "registered" for the inviting organisation, with the request' do
          send(walk)

          registered = activities_of(invitee, :registered)
          expect(registered.pluck(:organisation_id)).to eq([organisation.id])
          expect(registered.first.ip_address).to be_present
        end

        it 'signs the new account in' do
          send(walk)
          follow_redirect!

          expect(controller.current_user).to eq(invitee)
        end

        it 'leaves nothing behind when the password is refused' do
          expect { send(walk, password: 'short') }.not_to(change { written_rows })

          expect(response).to have_http_status(:unprocessable_content).or have_http_status(:ok)
          expect(response.body).to include('type="password"')
          expect(invitation.reload.accepted_at).to be_nil
        end

        # All or nothing: the account, the membership, the stamp and the activities commit
        # together. An account without a membership could sign in and belong nowhere.
        it 'leaves no account behind when the membership cannot be written' do
          allow_any_instance_of(Membership).to receive(:valid?).and_return(false)

          expect { send(walk) }.not_to(change { written_rows })

          expect(response).to have_http_status(:unprocessable_content).or have_http_status(:ok)
          expect(invitation.reload.accepted_at).to be_nil
        end

        it 'starts the new account in the language of the page' do
          send(walk, headers: { 'HTTP_ACCEPT_LANGUAGE' => 'en-GB,en;q=0.9' })

          expect(invitee.language_preference).to eq('en')
        end

        # The activity is a note. A header the database refuses to store (bytes that
        # are no UTF-8) must not decide whether somebody joins.
        it 'accepts with a User-Agent the database cannot store, and notes what is left of it' do
          expect { send(walk, headers: { 'HTTP_USER_AGENT' => "Mozilla \xFF\xFE".b }) }
            .to change(Membership, :count).by(1)

          expect(activities_of(invitee, :registered).pluck(:user_agent)).to eq(['Mozilla '])
        end
      else
        it 'writes no "registered" and keeps name and language of the account' do
          expect(Actors::AcceptInvitation).to receive(:new).with(hash_excluding(:first_name, :last_name)).and_call_original
          send(walk)

          expect(activities_of(invitee, :registered)).to be_empty
          expect(invitee).to have_attributes(first_name: 'Olga', last_name: 'Alt', language_preference: 'en')
        end
      end
    end
  end

  describe 'the sign-up form with a token' do
    it 'answers a refused password with the form and the error of the account' do
      sign_up_with_the_token(password: 'short')

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('input[name="user[password]"]')).to be_present
      expect(page.at_css('.lp-field-static')&.text).to eq(invited_email)
      expect(page.at_css('input[name="user[first_name]"]')['value']).to eq('Otto')
      expect(page.css('.lp-field-error').map(&:text)).to eq([User.new(password: 'short').tap(&:valid?).errors[:password].first])
    end

    # A second click or another tab: the invitation is accepted after the form
    # checked it and before the actor locks its row.
    it 'answers an invitation accepted in between with the start page and writes nothing' do
      allow(Actors::AcceptInvitation).to receive(:new).and_wrap_original do |original, **arguments|
        ActsAsTenant.without_tenant { arguments[:invitation].update_columns(accepted_at: 1.second.ago) }
        original.call(**arguments)
      end

      expect { sign_up_with_the_token }.not_to(change { written_rows })

      expect(response).to redirect_to(root_path)
      expect(flash[:notice]).to eq(I18n.t('flash.accept_invitations.invalid_invitation'))
    end

    # The address already has an account: the token proves the mailbox, not the
    # account, so the way leads through the sign-in and back to the acceptance page,
    # exactly as on the acceptance page itself. Nothing is written on the way.
    context 'when the invited address already has an account' do
      # With an organisation of its own: the sign-in turns away an account that
      # belongs nowhere, before any stored location counts.
      let!(:existing_account) do
        create(:user, email: invited_email, password: 'theirOwnPass1!').tap do |user|
          elsewhere = create(:organisation)
          ActsAsTenant.with_tenant(elsewhere) { create(:membership, user: user, organisation: elsewhere) }
        end
      end

      it 'leads to the sign-in and writes nothing' do
        expect { sign_up_with_the_token }.not_to(change { written_rows })

        expect(response).to redirect_to(new_user_session_path)
        expect(flash[:alert]).to eq(I18n.t('flash.accept_invitations.sign_in_required'))
        expect(invitation.reload.accepted_at).to be_nil
        expect(existing_account.reload.valid_password?('theirOwnPass1!')).to be(true)
      end

      it 'comes back to the acceptance page after the sign-in' do
        sign_up_with_the_token

        post user_session_path, params: { user: { email: invited_email, password: 'theirOwnPass1!' } }

        expect(response).to redirect_to(
          organisation_accept_invitation_path(organisation_id: organisation.id, token: invitation.token)
        )
      end
    end
  end

  # The table above is only as good as its list of doors. Whoever names the actor in a
  # new place adds the door to the table and its file here. Read: every line of app/ and
  # lib/ that is no comment. Not seen: a class found at run time (a name in a string) and
  # a caller outside those two directories.
  it 'knows every file that names the acceptance actor' do
    naming = Rails.root.glob('{app,lib}/**/*.{rb,erb,rake}').select do |file|
      file.each_line.any? { |line| !line.lstrip.start_with?('#') && line.match?(/\bAcceptInvitation\b/) }
    end
    naming = naming.map { |file| file.relative_path_from(Rails.root).to_s } - ['app/services/actors/accept_invitation.rb']

    expect(naming).to contain_exactly('app/controllers/organisations/accept_invitations_controller.rb',
                                      'app/controllers/users/registrations_controller.rb')
  end
end
