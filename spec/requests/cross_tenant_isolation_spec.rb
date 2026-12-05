# frozen_string_literal: true

require 'rails_helper'

# What: the resolvers that pick an organisation for a request (the tenant from the address
#       or the session, the organisation of a page under /org/, the choice of
#       organisations#set, the organisation a sign-in or the bare domain leads to) find
#       only organisations the person is an ACTIVE member of.
# Why:  they looked through every membership row, deactivated ones included, and refused a
#       deactivated member one step later with an answer of its own: a redirect to the
#       picker with "not authorised" where a stranger got a 404. That told the person the
#       organisation still knew them, and a sign-in or the bare domain could still lead
#       into it. A deactivated member is now a stranger to the organisation: the same
#       status, the same address, the same flash. Who may read what inside an
#       organisation is still decided by policies and scopes; nothing here changes them.
#
# Family 1 pins what a stranger gets, family 2 that a deactivated member gets exactly that,
# family 3 where a sign-in and the bare domain lead.
RSpec.describe 'Organisations a person may not enter', :ci_guard, type: :request do
  let(:own) { create(:organisation, name: 'Eigenwerk GmbH') }
  let(:other) { create(:organisation, name: 'Fremdhaus AG') }

  def join(user, organisation, active:, at: Time.current)
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, active: active, created_at: at)
    end
  end

  def answer
    { status: response.status, location: response.location, flash: flash.to_hash }
  end

  def open_own_page
    get organisation_root_path(own)
    expect(response).to have_http_status(:ok)
    expect(session[:current_organisation_id]).to eq(own.id)
  end

  after { ActsAsTenant.current_tenant = nil }

  # Every answer below is the stranger's (family 1); family 2 runs the same examples for a
  # member deactivated in the other organisation.
  shared_examples 'an outsider of the other organisation' do
    before { sign_in person }

    it 'gets a 404 for a page of it while the session is in their own organisation' do
      Prosopite.pause do
        open_own_page
        get organisation_root_path(other)
      end

      expect(answer).to eq(status: 404, location: nil, flash: {})
      expect(session[:current_organisation_id]).to eq(own.id)
    end

    it 'gets the same 404 for a write into it' do
      Prosopite.pause do
        open_own_page
        expect do
          post organisation_personal_tasks_path(other), params: { personal_task: { title: 'Notiz' } }
        end.not_to change(PersonalTask.unscoped, :count)
      end

      expect(answer).to eq(status: 404, location: nil, flash: {})
    end

    it 'is sent to the picker, without a word, when the session names no organisation' do
      get organisation_root_path(other)

      expect(answer).to eq(status: 302, location: "http://www.example.com#{select_organisation_path}", flash: {})
      expect(session[:current_organisation_id]).to be_nil
    end

    it 'cannot choose it in the picker' do
      post set_organisation_path, params: { organisation_id: other.id }

      expect(answer).to eq(status: 302, location: "http://www.example.com#{select_organisation_path}",
                           flash: { 'alert' => I18n.t('flash.organisations.select_error') })
      expect(session[:current_organisation_id]).to be_nil
    end
  end

  describe 'family 1: a stranger to the other organisation' do
    let(:person) { create(:user) }

    before { join(person, own, active: true) }

    it_behaves_like 'an outsider of the other organisation'
  end

  describe 'family 2: a member deactivated in the other organisation' do
    let(:person) { create(:user) }

    before do
      join(person, own, active: true)
      join(person, other, active: false)
    end

    it_behaves_like 'an outsider of the other organisation'

    # Deactivated while working there: the session still names the organisation. It is
    # forgotten like the organisation of somebody who was removed, and the picker answers
    # as it answers a stranger whose session names nothing.
    it 'forgets it as the organisation of the session' do
      membership = Membership.find_by(user: person, organisation: other)
      membership.update!(active: true)
      sign_in person
      Prosopite.pause do
        get organisation_root_path(other) # still active: the page moves the session there
        expect(session[:current_organisation_id]).to eq(other.id)
        membership.update!(active: false)

        get organisation_root_path(other)
      end

      expect(answer).to eq(status: 302, location: "http://www.example.com#{select_organisation_path}", flash: {})
      expect(session[:current_organisation_id]).to be_nil
    end

    it 'still enters the organisation they are active in' do
      sign_in person
      open_own_page
    end
  end

  describe 'family 3: where a sign-in and the bare domain lead' do
    let(:person) { create(:user, password: 'password123') }

    def sign_in_through_the_form
      post user_session_path, params: { user: { email: person.email, password: 'password123' } }
    end

    context 'with no active organisation, only one the person was deactivated in' do
      before { join(person, other, active: false) }

      it 'chooses no organisation and leads to the picker' do
        Prosopite.pause do
          sign_in_through_the_form
          expect(response).to redirect_to(select_organisation_path)
          expect(session[:current_organisation_id]).to be_nil

          follow_redirect!
        end

        expect(response).to have_http_status(:ok)
      end
    end

    context 'with one active organisation and an older one the person was deactivated in' do
      before do
        join(person, other, active: false, at: 1.week.ago)
        join(person, own, active: true, at: 1.day.ago)
      end

      it 'signs in straight into the active one' do
        sign_in_through_the_form

        expect(response).to redirect_to(organisation_root_path(own))
        expect(session[:current_organisation_id]).to eq(own.id)
      end

      it 'leads the bare domain to the active one, not to the one joined first' do
        sign_in person
        get root_path

        expect(response).to redirect_to(organisation_root_path(own))
      end

      it 'forwards a signed-in visit of the sign-in page to the active one' do
        sign_in person
        get new_user_session_path

        expect(response).to redirect_to(organisation_root_path(own))
      end
    end
  end
end
