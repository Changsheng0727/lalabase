# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Membership management', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:admin) { create(:user) }
  let(:member) { create(:user, first_name: 'Anna', last_name: 'Berg') }
  let(:role) { create(:role, organisation: organisation, title: 'Standard-Benutzer') }
  let(:admin_membership) { create(:membership, organisation: organisation, user: admin, role: create(:admin_role, organisation: organisation)) }
  let(:membership) { create(:membership, organisation: organisation, user: member, role: role) }
  let(:invitation) { create(:invitation, organisation: organisation, inviter: admin, email: 'invitee@example.com', sent_at: 1.day.ago) }

  before do
    @previous_queue_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    ActsAsTenant.current_tenant = organisation
    admin_membership
    membership
    invitation
    sign_in admin
  end

  after do
    ActsAsTenant.current_tenant = nil
    ActiveJob::Base.queue_adapter = @previous_queue_adapter
  end

  def workspace
    Nokogiri::HTML(response.body).at_css('#members_workspace')
  end

  it 'renders compact rows, local dates and a copy action without embedding the token anywhere' do
    get organisation_memberships_path(organisation)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(invitation.token, 'tr[data-href]')
    expect(workspace.css('thead th').map(&:text).join).not_to include('Aktiv')
    expect(workspace.at_css("#membership_#{membership.id} time").text).to eq(I18n.l(membership.created_at.to_date))
    # The invite is the head's "+" since 2026-11-11, outside the workspace frame.
    invite = Nokogiri::HTML(response.body).css("a[href='#{new_organisation_invitation_path(organisation)}'][title='#{I18n.t('member_management.invite')}']")
    expect(invite.size).to eq(1)
    expect(workspace.at_css("#membership_#{admin_membership.id}").text).to include('du')
    expect(workspace.at_css("#membership_#{admin_membership.id}").text).not_to include('Aus der Organisation entfernen')
    expect(workspace.at_css("#membership_#{membership.id}").text).to include('Aus der Organisation entfernen')
    expect(workspace.css('input[type="search"]')).to be_empty
  end

  # An invitation sent for conversations is sent again on the line of a conversation, by
  # somebody who takes part: its period runs per conversation, and one from here would bring
  # the address into none of them (InvitationPolicy#resend?).
  it 'shows the effective fallback and offers neither the link nor a resend for conversation invitations' do
    private_invitation = create(:invitation, organisation: organisation, conversation_only: true)
    get organisation_memberships_path(organisation)

    blank_option = ->(record) { workspace.at_css("#invitation_#{record.id}_role option[value='']").text }
    expect(blank_option.call(invitation)).to eq(I18n.t('member_management.default_role'))
    expect(blank_option.call(private_invitation)).to eq(I18n.t('organisations.roles.index.role_labels.guest'))
    expect(response.body).not_to include(copy_link_organisation_invitation_path(organisation, private_invitation))
    expect(response.body).not_to include(resend_organisation_invitation_path(organisation, private_invitation))
    expect(response.body).to include(resend_organisation_invitation_path(organisation, invitation))
  end

  it 'shows a read-only list without invitation controls or role dropdowns for non-admins' do
    sign_in member
    get organisation_memberships_path(organisation)

    expect(response).to have_http_status(:ok)
    expect(workspace.css('select, .more-menu, #pending-invitations')).to be_empty
    expect(Nokogiri::HTML(response.body).css("a[href='#{new_organisation_invitation_path(organisation)}']")).to be_empty
    expect(response.body).not_to include(invitation.email, invitation.token)
  end

  it 'opens the selected membership beside the list and redirects legacy edit links there' do
    get edit_organisation_membership_path(organisation, membership)
    expect(response).to redirect_to(organisation_memberships_path(organisation, membership_id: membership.id))
    follow_redirect!

    expect(workspace.css('.members-panel').size).to eq(1)
    expect(workspace.at_css('.members-row--selected')['id']).to eq("membership_#{membership.id}")
    expect(workspace.at_css('.members-panel').text).to include('Änderungen greifen sofort.', member.email)
    expect(workspace.at_css('.members-panel').text).not_to include('Speichern', 'Abbrechen')
  end

  it 'updates just the selected field and preserves the open panel and filters' do
    patch organisation_membership_path(organisation, membership), params: { membership: { active: false }, membership_id: membership.id, q: 'Anna', sort: 'role' }

    expect(response).to have_http_status(:see_other)
    expect(membership.reload).not_to be_active
    expect(membership.role_id).to eq(role.id)
    follow_redirect!
    expect(workspace.at_css('.members-panel').text).to include('Anna')
    expect(workspace.at_css('.members-row--selected').text).to include('gesperrt')
  end

  it 'updates database roles including memberships without an old role' do
    membership.update_column(:role_id, nil)
    patch organisation_membership_path(organisation, membership), params: { membership: { role_id: role.id } }
    expect(response).to have_http_status(:see_other)
    expect(membership.reload.role_id).to eq(role.id)
  end

  it 'rejects foreign organisation roles without changing the membership' do
    foreign_role = ActsAsTenant.without_tenant { create(:role, organisation: create(:organisation)) }
    patch organisation_membership_path(organisation, membership), params: { membership: { role_id: foreign_role.id } }
    expect(response).to have_http_status(:not_found)
    expect(membership.reload.role_id).to eq(role.id)
  end

  it 'renders validation failures in the lane with the role options still available' do
    patch organisation_membership_path(organisation, membership), params: { membership: { active: nil }, membership_id: membership.id }
    expect(response).to have_http_status(:unprocessable_content)
    expect(workspace.at_css('.members-panel [role="alert"]')).to be_present
    expect(workspace.css('.members-panel select option').map(&:text)).to include(role.title)
    expect(membership.reload).to be_active
  end

  it 'denies non-admin direct edits and self-removal' do
    delete organisation_membership_path(organisation, admin_membership), as: :json
    expect(response).to redirect_to(root_path)
    expect(admin_membership.reload).to be_persisted
    sign_in member
    patch organisation_membership_path(organisation, membership), params: { membership: { role_id: admin_membership.role_id } }, as: :json
    expect(response).to redirect_to(root_path)
    get organisation_memberships_path(organisation, membership_id: membership.id), as: :json
    expect(response).to redirect_to(root_path)
  end

  it 'searches names and emails and sorts by name, role and date' do
    get organisation_memberships_path(organisation), params: { q: member.email, sort: 'since', direction: 'desc' }
    expect(workspace.css('tbody .members-row').map { |row| row['id'] }).to eq(["membership_#{membership.id}"])
    get organisation_memberships_path(organisation), params: { sort: 'role' }
    expect(workspace.css('tbody .members-row').first['id']).to eq("membership_#{admin_membership.id}")
    get organisation_memberships_path(organisation), params: { sort: 'name' }
    names = workspace.css('tbody .members-name').map(&:text)
    expect(names).to eq(names.sort_by(&:downcase))
  end

  it 'offers search starting at twelve visible members' do
    9.times { create(:membership, organisation: organisation, role: role, user: create(:user)) }
    get organisation_memberships_path(organisation)
    expect(workspace.css('input[type="search"]')).to be_empty
    ActsAsTenant.with_tenant(organisation) { create(:membership, organisation: organisation, role: role, user: create(:user)) }
    get organisation_memberships_path(organisation)
    expect(workspace.css('input[type="search"]').size).to eq(1)
  end

  describe 'the role and the language of a pending invitation' do
    # address => the entry its select shows
    def chosen(field)
      workspace.css('#pending-invitations li').to_h do |row|
        select = row.at_css("select[name='invitation[#{field}]']")
        [row.at_css('span').text.squish, select.css('option[selected]').map { |option| option.text.squish }]
      end
    end

    it 'shows the role an invitation names, and "default role" for one that names none' do
      create(:invitation, organisation: organisation, inviter: admin, email: 'lead@example.com', role: role,
                          sent_at: 2.days.ago)

      get organisation_memberships_path(organisation)

      expect(chosen(:role_id)).to eq('invitee@example.com' => ['Standardrolle'], 'lead@example.com' => ['Standard-Benutzer'])
    end

    it 'shows the language of an invitation by its own name, and none for one without a language' do
      create(:invitation, organisation: organisation, inviter: admin, email: 'english@example.com', locale: 'en',
                          sent_at: 2.days.ago)
      create(:invitation, organisation: organisation, inviter: admin, email: 'unknown@example.com', sent_at: 2.days.ago)
        .update_column(:locale, 'fr')

      get organisation_memberships_path(organisation)

      expect(chosen(:locale)).to eq('invitee@example.com' => ['–'], 'english@example.com' => ['English'],
                                    'unknown@example.com' => ['–'])
      row = workspace.css('#pending-invitations li').find { |item| item.text.include?('english@example.com') }
      expect(row.css("select[name='invitation[locale]'] option").map { |option| option['value'] }).to eq(%w[de en])
    end

    it 'reads the roles of all invitations at once' do
      roles = Array.new(3) { |index| create(:role, organisation: organisation, title: "Rolle #{index}") }
      count = lambda do
        capture_sql { get organisation_memberships_path(organisation) }.grep(/FROM "(roles|permissions)"/).size
      end

      create(:invitation, organisation: organisation, inviter: admin, role: roles[0], sent_at: 1.hour.ago)
      with_one = count.call
      create(:invitation, organisation: organisation, inviter: admin, role: roles[1], sent_at: 1.hour.ago)
      create(:invitation, organisation: organisation, inviter: admin, role: roles[2], sent_at: 1.hour.ago)

      with_three = count.call

      expect(workspace.css('#pending-invitations li').size).to eq(4)
      expect(with_three).to eq(with_one)
    end

    # Each select is a form of its own that sends one field to the invitation, named
    # for a screen reader by the address it belongs to. None stands inside the menu
    # or inside another form: the menu's entries are forms as well.
    it 'gives every invitation a role select and a language select, each a form of its own' do
      get organisation_memberships_path(organisation)

      row = workspace.at_css('#pending-invitations li')
      forms = row.css('form').select { |form| form.at_css('select') }
      expect(forms.map { |form| form['action'] }).to eq([organisation_invitation_path(organisation, invitation)] * 2)
      expect(forms.map { |form| form.at_css('input[name="_method"]')['value'] }).to eq(%w[patch patch])
      expect(forms.map { |form| form.css('select').map { |select| select['name'] } })
        .to eq([['invitation[role_id]'], ['invitation[locale]']])
      expect(row.css('select').map { |select| select['aria-label'] })
        .to eq([I18n.t('member_management.invitation_role_for', email: 'invitee@example.com'),
                I18n.t('member_management.invitation_language_for', email: 'invitee@example.com')])
      expect(row.css('select').map { |select| select['id'] })
        .to eq(["invitation_#{invitation.id}_role", "invitation_#{invitation.id}_locale"])
      expect(row.css('form form, details select')).to be_empty
      # Without scripts nothing sends a select by itself: each form has its button.
      expect(forms.map { |form| form.css('noscript button[type="submit"]').map { |button| button.text.squish } })
        .to eq([[I18n.t('member_management.apply')]] * 2)
      # The raw markup, too: a parser moves a nested form out, and it would pass above.
      markup = response.body[%r{<li class="members-invitation-row">.*?</li>}m]
      expect(markup.scan(%r{<form|</form>})).to eq(['<form', '</form>'] * markup.scan('<form').size)
    end

    it 'keeps the state of the list in both forms' do
      get organisation_memberships_path(organisation, sort: 'role', direction: 'desc')

      forms = workspace.css('#pending-invitations li form').select { |form| form.at_css('select') }
      expect(forms.map { |form| form.css('input[type="hidden"][name="sort"], input[type="hidden"][name="direction"]').map { |input| input['value'] } })
        .to eq([%w[role desc]] * 2)
    end

    # A role an invitation cannot carry stays in the select, disabled and marked, and
    # the sentence that says why stands once under the list, tied to every role select.
    it 'shows a role with administration power disabled, with the sentence once under the list' do
      create(:invitation, organisation: organisation, inviter: admin, email: 'lead@example.com', sent_at: 2.days.ago)

      get organisation_memberships_path(organisation)

      list = workspace.at_css('#pending-invitations')
      disabled = list.css("select[name='invitation[role_id]']").map { |select| select.css('option[disabled]').map { |option| option.text.squish } }
      expect(disabled).to eq([['Account-Admin (nicht per Einladung)']] * 2)
      sentences = list.css('#invitation-role-refused')
      expect(sentences.map { |sentence| sentence.text.squish }).to eq([I18n.t('member_management.invitation_role_refused')])
      expect(list.css("select[name='invitation[role_id]']").map { |select| select['aria-describedby'] })
        .to eq(%w[invitation-role-refused invitation-role-refused])
      expect(list.css("select[name='invitation[locale]']").map { |select| select['aria-describedby'] }).to eq([nil, nil])
    end
  end

  describe 'the pending invitations of an organisation without a role of administration power in sight' do
    # The admin role itself is such a role, so the sentence is there whenever an admin
    # looks. Without any refused role the list has no sentence and no pointer to one.
    it 'has no sentence under the list' do
      allow_any_instance_of(Role).to receive(:grantable_by_invitation?).and_return(true)

      get organisation_memberships_path(organisation)

      list = workspace.at_css('#pending-invitations')
      expect(list.css('select[name="invitation[role_id]"]').size).to eq(1)
      expect(list.at_css('#invitation-role-refused')).to be_nil
      expect(list.at_css('select[name="invitation[role_id]"]')['aria-describedby']).to be_nil
      expect(list.css('option[disabled]')).to be_empty
    end
  end

  # UserActivity takes the account's first organisation when none is named. For
  # a member of several organisations that is not necessarily this one.
  it 'records a change of role in this organisation, also for a member of another one' do
    ActsAsTenant.without_tenant do
      older = create(:organisation)
      create(:membership, organisation: older, user: member, role: create(:role, organisation: older), created_at: 1.year.ago)
    end
    new_role = create(:role, organisation: organisation, title: 'Projektleitung')

    patch organisation_membership_path(organisation, membership), params: { membership: { role_id: new_role.id } }

    changes = UserActivity.where(user_id: member.id, action: %w[role_removed role_assigned])
    expect(changes.pluck(:action, :organisation_id)).to contain_exactly(['role_removed', organisation.id],
                                                                        ['role_assigned', organisation.id])
  end

  it 'withdraws no invitation of another organisation' do
    foreign_invitation = ActsAsTenant.without_tenant { create(:invitation, organisation: create(:organisation)) }

    delete organisation_invitation_path(organisation, foreign_invitation)

    expect(response).to have_http_status(:not_found)
    expect(ActsAsTenant.without_tenant { Invitation.exists?(foreign_invitation.id) }).to be(true)
  end

  # The lookup goes through the policy scope: to a member who is no admin the list of
  # invitations does not exist, so the answer is that of an invitation that does not
  # exist, and nothing is withdrawn.
  it 'answers a member without the admin role 404 for withdrawing an invitation of this organisation' do
    sign_in member

    delete organisation_invitation_path(organisation, invitation)

    expect(response).to have_http_status(:not_found)
    expect(Invitation.exists?(invitation.id)).to be(true)
  end

  it 'cannot copy, resend or edit records from another organisation through this organisation' do
    foreign_invitation, foreign_membership = ActsAsTenant.without_tenant do
      foreign_org = create(:organisation)
      [create(:invitation, organisation: foreign_org), create(:membership, organisation: foreign_org)]
    end
    get copy_link_organisation_invitation_path(organisation, foreign_invitation), as: :json
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include(foreign_invitation.token)
    sign_in admin # request specs lose the session cookie after a handled 404
    expect { post resend_organisation_invitation_path(organisation, foreign_invitation), as: :json }.not_to have_enqueued_mail(InvitationMailer, :invite_email)
    expect(response).to have_http_status(:not_found)
    sign_in admin
    patch organisation_membership_path(organisation, foreign_membership), params: { membership: { active: false } }, as: :json
    expect(response).to have_http_status(:not_found)
    expect(foreign_membership.reload).to be_active
  end

  it 'only returns the invitation URL on an authorized, non-cacheable explicit request' do
    get copy_link_organisation_invitation_path(organisation, invitation), as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['url']).to include(invitation.token)
    expect(response.headers['Cache-Control']).to include('no-store')
    sign_in member
    get copy_link_organisation_invitation_path(organisation, invitation), as: :json
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include(invitation.token)
  end

  it 'resends pending invitations, refreshes validity and enqueues exactly one email' do
    invitation.update!(sent_at: 1.week.ago)
    expect do
      post resend_organisation_invitation_path(organisation, invitation)
    end.to have_enqueued_mail(InvitationMailer, :invite_email).once
    expect(ActsAsTenant.with_tenant(organisation) { invitation.reload.sent_at }).to be_within(5.seconds).of(Time.current)
    expect(response).to redirect_to(organisation_memberships_path(organisation))
  end

  it 'does not resend accepted invitations or allow non-admin resends' do
    invitation.update!(accepted_at: Time.current)
    expect { post resend_organisation_invitation_path(organisation, invitation), as: :json }.not_to have_enqueued_mail(InvitationMailer, :invite_email)
    expect(response).to redirect_to(root_path)
    get copy_link_organisation_invitation_path(organisation, invitation), as: :json
    expect(response).to redirect_to(root_path)
    sign_in member
    expect { post resend_organisation_invitation_path(organisation, invitation) }.not_to have_enqueued_mail(InvitationMailer, :invite_email)
    expect(response).to have_http_status(:not_found)
  end
end
