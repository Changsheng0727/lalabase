# frozen_string_literal: true

require 'rails_helper'

# An invitation can name the role the person gets on acceptance. An invitation link can be
# forwarded, so it never carries administration power: not the admin role and no role that
# holds a right of the category "accounts". The form shows such roles disabled and says
# why; a crafted request gets the same sentence from the server. A role the inviter cannot
# name at all (another organisation's, a deleted one, an invented id) gets one other answer,
# the same for all of them.
RSpec.describe 'Inviting with a role', :ci_guard, type: :request do
  include ActiveJob::TestHelper

  let(:organisation) { create(:organisation) }

  # First: the roles below are created before the other hooks run.
  before { ActsAsTenant.current_tenant = organisation }

  let(:admin) { create(:user) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let!(:default_role) { create(:role, organisation: organisation, title: 'Mitarbeit', is_default: true) }
  let!(:project_role) do
    create(:role, organisation: organisation, title: 'Projektleitung').tap do |role|
      create(:permission, role: role, category: 'projects', action: 'create_new_projects', allowed: true)
    end
  end
  let(:refused_sentence) { I18n.t('member_management.invitation_role_refused') }
  let(:unavailable_sentence) { I18n.t('organisations.invitations.new.role_unavailable') }

  before do
    @previous_queue_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    create(:membership, organisation: organisation, user: admin, role: admin_role)
    sign_in admin
  end

  after do
    ActsAsTenant.current_tenant = nil
    ActiveJob::Base.queue_adapter = @previous_queue_adapter
  end

  def invite(role_id: :none, email: 'otto.neu@example.com')
    invitation = { email: email }
    invitation[:role_id] = role_id unless role_id == :none
    post organisation_invitations_path(organisation), params: { invitation: invitation }
  end

  def invitations
    Invitation.where(organisation_id: organisation.id)
  end

  def role_with_accounts_right(action, allowed: true)
    create(:role, organisation: organisation, title: "Verwaltung #{action}").tap do |role|
      create(:permission, role: role, category: 'accounts', action: action, allowed: allowed)
    end
  end

  def form
    Nokogiri::HTML(response.body)
  end

  def role_options
    form.css('select[name="invitation[role_id]"] option')
  end

  # The sentence under the role field. Read from there and not from the page: the
  # sentence about roles with administration power also stands below the field as
  # an explanation whenever such a role is in the list.
  def role_error
    form.at_css('#invitation-role-error')&.text&.strip
  end

  # What a refusal looks like, whatever its reason: the form again with the sentence
  # at the field, nothing stored, no mail.
  def expect_refused_with(sentence)
    expect(response).to have_http_status(:unprocessable_content)
    expect(role_error).to eq(sentence)
    select = form.at_css('select[name="invitation[role_id]"]')
    expect(select['aria-invalid']).to eq('true')
    expect(select['aria-describedby'].split).to include('invitation-role-error')
    expect(invitations).to be_empty
    expect(enqueued_jobs).to be_empty
  end

  describe 'sending the invitation' do
    it 'stores the chosen role and sends one mail' do
      expect { invite(role_id: project_role.id) }
        .to have_enqueued_mail(InvitationMailer, :invite_email).once

      expect(response).to redirect_to(organisation_memberships_path(organisation))
      expect(invitations.pluck(:email, :role_id)).to eq([['otto.neu@example.com', project_role.id]])
    end

    it 'stores no role when the form names none' do
      expect { invite }.to have_enqueued_mail(InvitationMailer, :invite_email).once

      expect(invitations.pluck(:role_id)).to eq([nil])
    end

    it 'stores no role for an empty value' do
      invite(role_id: '')

      expect(response).to redirect_to(organisation_memberships_path(organisation))
      expect(invitations.pluck(:role_id)).to eq([nil])
    end

    it 'takes a role whose rights of the category "accounts" are stored but not allowed' do
      role = role_with_accounts_right('manage_users', allowed: false)

      invite(role_id: role.id)

      expect(invitations.pluck(:role_id)).to eq([role.id])
    end
  end

  describe 'a role the inviter cannot name' do
    let(:elsewhere) { create(:organisation) }
    let(:foreign_role) { ActsAsTenant.with_tenant(elsewhere) { create(:role, organisation: elsewhere, title: 'Fremd') } }

    let(:deleted_role) { create(:role, organisation: organisation, title: 'Gelöscht').tap(&:destroy!) }

    # One answer for all of them, in status and in every sentence of the form: the
    # answer does not tell a role of another organisation from one that never was.
    {
      'the role of another organisation' => -> { foreign_role.id },
      'a deleted role' => -> { deleted_role.id },
      'an invented id' => -> { SecureRandom.uuid },
      'a text that is no id' => -> { 'no-such-role' },
      'a list' => -> { [project_role.id] },
      'a list of nothing' => -> { [''] },
      'a hash' => -> { { id: project_role.id } }
    }.each do |what, value|
      it "refuses #{what} with the one answer" do
        invite(role_id: instance_exec(&value))

        expect_refused_with(unavailable_sentence)
        expect([response.status, role_error, form.css('#invitation-errors li').map(&:text)])
          .to eq([422, unavailable_sentence, []])
      end
    end

    # The admin role of another organisation is a role with administration power
    # too. It gets the answer of a role that does not exist, not the other one.
    it 'answers the admin role of another organisation like an invented id' do
      invite(role_id: ActsAsTenant.with_tenant(elsewhere) { create(:admin_role, organisation: elsewhere) }.id)

      expect_refused_with(unavailable_sentence)
    end

    it 'names a refused address at the same time' do
      invite(role_id: foreign_role.id, email: 'no-address')

      expect_refused_with(unavailable_sentence)
      expect(form.css('#invitation-errors li').size).to eq(1)
    end
  end

  describe 'a role that carries administration power' do
    it 'refuses the admin role with the sentence that says why' do
      invite(role_id: admin_role.id)

      expect_refused_with(refused_sentence)
    end

    Permission::CATEGORIES.fetch(:accounts).each do |action|
      it "refuses a role that holds the right #{action}" do
        invite(role_id: role_with_accounts_right(action).id)

        expect_refused_with(refused_sentence)
      end
    end

    # The sentence under the field as the refusal is the sentence the form shows as an
    # explanation while such a role is in the list. Refused, the page says it once, and
    # the field points at it once.
    it 'says the sentence once on the page when it is the refusal' do
      invite(role_id: admin_role.id)

      expect(form.css('p').count { |paragraph| paragraph.text.strip == refused_sentence }).to eq(1)
      expect(form.at_css('#invitation-role-refused')).to be_nil
      expect(form.at_css('select[name="invitation[role_id]"]')['aria-describedby'].split)
        .to eq(%w[invitation-role-error invitation-role-hint])
    end

    it 'keeps the explanation beside another refusal' do
      invite(role_id: SecureRandom.uuid)

      expect(role_error).to eq(unavailable_sentence)
      expect(form.at_css('#invitation-role-refused').text.strip).to eq(refused_sentence)
      expect(form.at_css('select[name="invitation[role_id]"]')['aria-describedby'].split)
        .to eq(%w[invitation-role-error invitation-role-hint invitation-role-refused])
    end

    it 'knows five rights of the category, so a sixth joins the examples above' do
      expect(Permission::CATEGORIES.fetch(:accounts).size).to eq(5)
    end

    it 'says the same in English' do
      post organisation_invitations_path(organisation, locale: 'en'),
           params: { invitation: { email: 'otto.neu@example.com', role_id: admin_role.id } }

      english = I18n.t('member_management.invitation_role_refused', locale: :en)
      expect(english).not_to eq(refused_sentence)
      expect_refused_with(english)
    end
  end

  describe 'who may invite' do
    let(:member) { create(:user) }
    let(:manager_role) { role_with_accounts_right('add_edit_delete_roles') }

    [['a member with the default role', :default_role], ['a member who may manage roles', :manager_role]].each do |who, role|
      context "when #{who} asks" do
        before do
          create(:membership, organisation: organisation, user: member, role: send(role))
          sign_in member
        end

        it 'shows no form' do
          get new_organisation_invitation_path(organisation)

          expect(response).to redirect_to(root_path)
          expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
        end

        it 'creates nothing' do
          invite(role_id: project_role.id)

          expect(response).to redirect_to(root_path)
          expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
          expect(invitations).to be_empty
          expect(enqueued_jobs).to be_empty
        end
      end
    end
  end

  describe 'the form' do
    let(:elsewhere) { create(:organisation) }

    it 'lists the roles of this organisation and never a foreign one' do
      ActsAsTenant.with_tenant(elsewhere) { create(:role, organisation: elsewhere, title: 'Fremde Rolle') }

      get new_organisation_invitation_path(organisation)

      expect(response).to have_http_status(:ok)
      expect(role_options.map { |option| option['value'] }).to contain_exactly(admin_role.id, default_role.id, project_role.id)
      expect(form.at_css('select[name="invitation[role_id]"]')['required']).to be_nil
      expect(response.body).not_to include('Fremde Rolle')
    end

    it 'shows a refused role disabled, with a suffix, and the sentence tied to the field' do
      office = role_with_accounts_right('manage_users')

      get new_organisation_invitation_path(organisation)

      disabled = role_options.select { |option| option['disabled'] }
      expect(disabled.map { |option| option['value'] }).to contain_exactly(admin_role.id, office.id)
      expect(disabled.map { |option| option.text.strip }).to contain_exactly(
        I18n.t('member_management.invitation_role_disabled', role: 'Account-Admin'),
        I18n.t('member_management.invitation_role_disabled', role: office.title)
      )
      sentence = form.css('p').find { |paragraph| paragraph.text.strip == refused_sentence }
      expect(sentence).to be_present
      expect(form.at_css('select[name="invitation[role_id]"]')['aria-describedby'].split).to include(sentence['id'])
      expect(role_error).to be_nil
    end

    # An organisation always has its admin role, so the page always has a refused
    # role. The field itself is asked with a list that has none.
    it 'says nothing about refused roles when every role in the list may be given' do
      field = lambda do |titles|
        roles = Role.includes(:permissions).where(title: titles).order(:title).to_a
        Nokogiri::HTML.fragment(ApplicationController.render(
                                  partial: 'organisations/invitations/role_field',
                                  locals: { roles: roles, default_role: default_role, selected: nil, error: nil }
                                ))
      end

      with_refused = field.call([admin_role.title, 'Mitarbeit', 'Projektleitung'])
      without = field.call(%w[Mitarbeit Projektleitung])

      expect(with_refused.css('p').map { |paragraph| paragraph.text.strip }).to include(refused_sentence)
      expect(without.css('option').map { |option| option.text.strip }).to eq(%w[Mitarbeit Projektleitung])
      expect(without.css('option[disabled]')).to be_empty
      expect(without.css('p').map { |paragraph| paragraph.text.strip }).to eq([I18n.t('organisations.invitations.new.role_hint')])
      expect(without.at_css('select')['aria-describedby']).to eq('invitation-role-hint')
    end

    it 'leaves the roles that may be given enabled, under their own names' do
      get new_organisation_invitation_path(organisation)

      enabled = role_options.reject { |option| option['disabled'] }
      expect(enabled.map { |option| option.text.strip }).to contain_exactly('Mitarbeit', 'Projektleitung')
    end

    it 'preselects the default role' do
      get new_organisation_invitation_path(organisation)

      expect(role_options.select { |option| option['selected'] }.map { |option| option['value'] }).to eq([default_role.id])
    end

    context 'when the default role carries administration power' do
      before { create(:permission, role: default_role, category: 'accounts', action: 'manage_users', allowed: true) }

      it 'shows it disabled, preselects nothing and asks for a choice' do
        get new_organisation_invitation_path(organisation)

        select = form.at_css('select[name="invitation[role_id]"]')
        expect(role_options.find { |option| option['value'] == default_role.id }['disabled']).to be_present
        expect(role_options.select { |option| option['selected'] && option['value'].present? }).to be_empty
        expect(role_options.first['value']).to eq('')
        expect(role_options.first.text.strip).to eq(I18n.t('organisations.invitations.new.role_prompt'))
        expect(select['required']).to be_present
      end
    end

    context 'when the organisation has no default role yet' do
      before { default_role.update!(is_default: false) }

      it 'offers "default role" as the first choice, selected, and asks for nothing' do
        get new_organisation_invitation_path(organisation)

        select = form.at_css('select[name="invitation[role_id]"]')
        expect(role_options.first['value']).to eq('')
        expect(role_options.first.text.strip).to eq(I18n.t('member_management.default_role'))
        expect(role_options.select { |option| option['selected'] && option['value'].present? }).to be_empty
        expect(select['required']).to be_nil
      end
    end

    it 'shows the form again with the chosen role after a refused address' do
      invite(role_id: project_role.id, email: 'no-address')

      expect(response).to have_http_status(:unprocessable_content)
      expect(role_options.select { |option| option['selected'] }.map { |option| option['value'] }).to eq([project_role.id])
      expect(invitations).to be_empty
    end
  end

  # Somebody was invited with the role and has not accepted yet. Until then the
  # role keeps its place: it is not deleted, and it gains no administration power.
  describe 'a role that a pending invitation carries' do
    let!(:invitation) do
      create(:invitation, organisation: organisation, inviter: admin, role: project_role, sent_at: 1.hour.ago)
    end
    let(:why_no_right) do
      Permission.new(role: project_role, category: 'accounts', action: 'manage_users', allowed: true)
                .tap(&:valid?).errors.full_messages_for(:allowed).sole
    end

    def give_manage_users
      patch organisation_role_path(organisation, project_role),
            params: { role: { title: 'Projektleitung' }, permissions: { accounts: { manage_users: '1' } } }
    end

    it 'cannot be deleted, and the answer says what to do' do
      delete organisation_role_path(organisation, project_role)

      expect(response).to redirect_to(organisation_roles_path)
      expect(flash[:alert]).to eq(I18n.t('flash.roles.has_invitations'))
      expect(Role.exists?(project_role.id)).to be(true)
      expect(invitation.reload.role_id).to eq(project_role.id)
    end

    it 'can be deleted once only an accepted invitation carries it, which is left without a role' do
      invitation.update!(accepted_at: Time.current)

      delete organisation_role_path(organisation, project_role)

      expect(flash[:notice]).to eq(I18n.t('flash.roles.deleted'))
      expect(Role.exists?(project_role.id)).to be(false)
      expect(invitation.reload.role_id).to be_nil
    end

    it 'cannot gain a right of the category "accounts" in the role form, and the form says why' do
      give_manage_users

      expect(response).to have_http_status(:unprocessable_content)
      expect(why_no_right).to start_with('Das Recht kann nicht erteilt werden')
      expect(Nokogiri::HTML(response.body).text).to include(why_no_right)
      expect(project_role.reload).to be_grantable_by_invitation
    end

    it 'can gain it once the invitation is withdrawn' do
      invitation.destroy!

      give_manage_users

      expect(response).to redirect_to(organisation_roles_path)
      expect(project_role.reload).not_to be_grantable_by_invitation
    end

    it 'keeps every other right open' do
      patch organisation_role_path(organisation, project_role),
            params: { role: { title: 'Projektleitung' }, permissions: { tickets: { delete_tickets: '1' } } }

      expect(response).to redirect_to(organisation_roles_path)
      expect(project_role.reload.has_permission?('tickets', 'delete_tickets')).to be(true)
    end
  end
  # Role and language of a pending invitation can be changed in the list, each through
  # a select of its own. The role goes through the same two refusals as a new
  # invitation, and nothing is written in any refusal.
  describe 'changing a pending invitation' do
    let!(:invitation) do
      create(:invitation, organisation: organisation, inviter: admin, email: 'otto.neu@example.com',
                          role: project_role, locale: 'de', sent_at: 1.hour.ago)
    end
    let(:list) { organisation_memberships_path(organisation) }

    def change(target = invitation, **form)
      patch organisation_invitation_path(organisation, target), params: { invitation: form }
    end

    def stored
      Invitation.unscoped.where(id: invitation.id).pick(:role_id, :locale, :email, :accepted_at)
    end

    def expect_nothing_changed
      expect(stored).to eq([project_role.id, 'de', 'otto.neu@example.com', nil])
      expect(enqueued_jobs).to be_empty
    end

    it 'changes the role' do
      change(role_id: default_role.id)

      expect(response).to redirect_to(list)
      expect(response).to have_http_status(:see_other)
      expect(flash[:notice]).to eq(I18n.t('flash.invitations.updated'))
      expect(stored).to eq([default_role.id, 'de', 'otto.neu@example.com', nil])
    end

    it 'changes the language and sends nothing' do
      change(locale: 'en')

      expect(response).to redirect_to(list)
      expect(flash[:notice]).to eq(I18n.t('flash.invitations.updated'))
      expect(stored).to eq([project_role.id, 'en', 'otto.neu@example.com', nil])
      expect(enqueued_jobs).to be_empty
    end

    it 'takes the role away for an empty value: the acceptance gives the default role then' do
      change(role_id: '')

      expect(flash[:notice]).to eq(I18n.t('flash.invitations.updated'))
      expect(stored.first).to be_nil
    end

    it 'never changes the address, whatever the request sends' do
      change(email: 'somebody.else@example.com', locale: 'en')

      expect(stored).to eq([project_role.id, 'en', 'otto.neu@example.com', nil])
    end

    it 'says nothing was changed when the same values come again' do
      change(role_id: project_role.id, locale: 'de')

      expect(response).to redirect_to(list)
      expect(flash[:notice]).to be_nil
      expect(flash[:alert]).to be_nil
      expect_nothing_changed
    end

    it 'leaves the language alone for an empty value, and says nothing' do
      change(locale: '')

      expect(response).to redirect_to(list)
      expect(flash[:notice]).to be_nil
      expect(flash[:alert]).to be_nil
      expect_nothing_changed
    end

    # Only a text names a language. Another shape changes nothing and says nothing,
    # like a field that was not sent.
    { 'a list' => ['en'], 'a hash' => { 'a' => 'en' } }.each do |shape, value|
      it "leaves the language alone for #{shape}, and says nothing" do
        change(locale: value)

        expect(response).to redirect_to(list)
        expect(response).to have_http_status(:see_other)
        expect(flash[:notice]).to be_nil
        expect(flash[:alert]).to be_nil
        expect_nothing_changed
      end
    end

    # Only the invitation is locked: a role deleted in the moment of the change is
    # refused by the database, and the list says so instead of an error page.
    it 'answers a role deleted between the check and the write on the list, with nothing written' do
      allow_any_instance_of(Invitation).to receive(:role_fits_the_invitation).and_wrap_original do |check|
        check.call
        Role.unscoped.where(id: default_role.id).delete_all
      end

      change(role_id: default_role.id)

      expect(response).to redirect_to(list)
      expect(flash[:alert]).to be_present
      expect(flash[:notice]).to be_nil
      expect_nothing_changed
    end

    it 'goes back to the list as the person left it' do
      patch organisation_invitation_path(organisation, invitation),
            params: { invitation: { locale: 'en' }, q: 'otto', sort: 'role', direction: 'desc' }

      expect(response).to redirect_to(organisation_memberships_path(organisation, q: 'otto', sort: 'role',
                                                                                  direction: 'desc'))
    end

    it 'answers an invitation of another organisation as one that does not exist' do
      foreign = ActsAsTenant.without_tenant { create(:invitation, organisation: create(:organisation), locale: 'de') }

      change(foreign, locale: 'en')

      expect(response).to have_http_status(:not_found)
      expect(ActsAsTenant.without_tenant { foreign.reload.locale }).to eq('de')
      # The same request for an invitation of this organisation is taken: the 404
      # above is about whose invitation it is, not about the address. (Signed in
      # again: the test session is written by the first answer, and an answer of
      # the error pages writes none.)
      sign_in admin
      change(locale: 'en')
      expect(stored[1]).to eq('en')
    end

    describe 'a role the admin cannot name' do
      let(:foreign_role) { ActsAsTenant.without_tenant { create(:role, organisation: create(:organisation)) } }
      let(:deleted_role_id) { create(:role, organisation: organisation).tap(&:destroy!).id }

      {
        'a role of another organisation' => -> { foreign_role.id },
        'a role that was deleted' => -> { deleted_role_id },
        'an invented id' => -> { SecureRandom.uuid },
        'a text that is no id' => -> { 'not-an-id' },
        'a list' => -> { [default_role.id] },
        'a hash' => -> { { id: default_role.id } }
      }.each do |name, value|
        it "refuses #{name} with one answer and changes nothing" do
          change(role_id: instance_exec(&value), locale: 'en')

          expect(response).to redirect_to(list)
          expect(flash[:alert]).to eq(unavailable_sentence)
          expect(flash[:notice]).to be_nil
          expect_nothing_changed
        end
      end
    end

    describe 'a role that carries administration power' do
      it 'refuses the account admin role with the sentence that says why, and changes nothing' do
        change(role_id: admin_role.id, locale: 'en')

        expect(response).to redirect_to(list)
        expect(flash[:alert]).to eq(refused_sentence)
        expect_nothing_changed
      end

      it 'refuses a role with a right of the category "accounts" the same way' do
        change(role_id: role_with_accounts_right('manage_users').id)

        expect(flash[:alert]).to eq(refused_sentence)
        expect_nothing_changed
      end

      # The model is the net behind the controller: the same rule, asked once more.
      it 'is refused by the model as well' do
        expect(invitation.change_while_pending(role: admin_role)).to be(false)

        expect(invitation.errors.full_messages.to_sentence).to include(refused_sentence)
        expect_nothing_changed
      end
    end

    it 'refuses a language the application does not offer and changes nothing' do
      change(locale: 'fr', role_id: default_role.id)

      expect(response).to redirect_to(list)
      expect(flash[:alert]).to include(Invitation.human_attribute_name(:locale))
      expect(flash[:notice]).to be_nil
      expect_nothing_changed
    end

    it 'refuses an invitation that was accepted' do
      invitation.update!(accepted_at: 1.minute.ago)
      accepted_at = invitation.reload.accepted_at

      change(role_id: default_role.id, locale: 'en')

      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
      expect(stored).to eq([project_role.id, 'de', 'otto.neu@example.com', accepted_at])
    end

    # The check on the copy the request loaded passes; the row under the lock says
    # "accepted". The answer is the one of every accepted invitation.
    it 'refuses an invitation that is accepted between the lookup and the lock' do
      allow_any_instance_of(Invitation).to receive(:change_while_pending).and_wrap_original do |original, **changes|
        Invitation.unscoped.where(id: invitation.id).update_all(accepted_at: Time.current)
        original.call(**changes)
      end

      change(role_id: default_role.id, locale: 'en')

      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
      expect(stored.first(2)).to eq([project_role.id, 'de'])
    end

    it 'answers an invitation that is withdrawn between the lookup and the lock as one that does not exist' do
      allow_any_instance_of(Invitation).to receive(:change_while_pending).and_wrap_original do |original, **changes|
        Invitation.unscoped.where(id: invitation.id).delete_all
        original.call(**changes)
      end

      change(locale: 'en')

      expect(response).to have_http_status(:not_found)
    end

    it 'refuses a member who is no admin' do
      member = create(:user)
      create(:membership, organisation: organisation, user: member, role: default_role)
      sign_in member

      change(role_id: default_role.id, locale: 'en')

      # The list of invitations is the admins': to anybody else no invitation exists.
      expect(response).to have_http_status(:not_found)
      expect_nothing_changed
      # The admin's same request is taken: the 404 above is about who asks.
      sign_in admin
      change(role_id: default_role.id, locale: 'en')
      expect(stored.first(2)).to eq([default_role.id, 'en'])
    end

    it 'refuses somebody who is not signed in' do
      sign_out admin

      change(locale: 'en')

      expect(response).to have_http_status(:redirect)
      expect_nothing_changed
    end

    ['a text', ''].each do |shape|
      it "answers a form sent as #{shape.inspect} as a missing form" do
        patch organisation_invitation_path(organisation, invitation), params: { invitation: shape }

        expect(response).to have_http_status(:bad_request)
        expect_nothing_changed
      end
    end

    it 'answers a request without a form as a missing form' do
      patch organisation_invitation_path(organisation, invitation)

      expect(response).to have_http_status(:bad_request)
      expect_nothing_changed
    end

    # The two refusals of a role that pending invitations carry say what to do, and
    # changing the role is now one of the two ways.
    it 'is one of the two ways the role refusals name' do
      [I18n.t('flash.roles.has_invitations', locale: :de),
       I18n.t('activerecord.errors.models.permission.attributes.allowed.forbidden_while_invited', locale: :de)]
        .each { |text| expect(text).to end_with('Ziehe die Einladungen zurück oder ändere ihre Rolle.') }
      [I18n.t('flash.roles.has_invitations', locale: :en),
       I18n.t('activerecord.errors.models.permission.attributes.allowed.forbidden_while_invited', locale: :en)]
        .each { |text| expect(text).to end_with('Withdraw the invitations or change their role.') }
    end

    it 'frees the role for deletion once the invitation names another one' do
      change(role_id: default_role.id)

      delete organisation_role_path(organisation, project_role)

      expect(flash[:notice]).to eq(I18n.t('flash.roles.deleted'))
      expect(Role.exists?(project_role.id)).to be(false)
    end
  end
end
