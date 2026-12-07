# frozen_string_literal: true

require 'rails_helper'

# The guest role on the roles page (P8a): shown as "Gast", its name fixed, never
# the default role. A default role that takes no seat would make every new
# member free, so this is a billing boundary.
RSpec.describe 'The guest role on the roles page', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:admin) { create(:user) }
  let!(:default_role) do
    ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Mitarbeit', is_default: true) }
  end
  let!(:guest) { Role.guest_for(organisation) }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, organisation: organisation, user: admin, role: create(:admin_role, organisation: organisation))
    end
    sign_in admin
  end

  it 'lists it as "Gast", without the button that makes it the default' do
    other = ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Extern') }

    get organisation_roles_path(organisation, locale: 'de')

    expect(response).to have_http_status(:ok)
    rows = Nokogiri::HTML(response.body).css('tbody tr').index_by { |tr| tr.at_css('td')&.text&.strip }
    expect(rows.keys).to include('Gast', 'Extern')
    # The button stands at a role that is not the default, so its absence says something.
    expect(rows['Extern'].to_html).to include(set_default_organisation_role_path(organisation, other))
    expect(rows['Gast'].to_html).not_to include(set_default_organisation_role_path(organisation, guest))
  end

  it 'refuses to make it the default, and the default stays' do
    post set_default_organisation_role_path(organisation, guest, locale: 'de')

    expect(response).to redirect_to(organisation_roles_path(organisation))
    expect(flash[:alert]).to eq(I18n.t('flash.roles.guest_no_default', locale: :de))
    expect(default_role.reload.is_default).to be(true)
    expect(guest.reload.is_default).to be(false)
  end

  it 'shows its name instead of a field in the editor' do
    get edit_organisation_role_path(organisation, guest, locale: 'de')

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include('name="role[title]"')
    expect(response.body).to include(I18n.t('views.organisations.roles.edit.guest_title_hint', locale: :de))
  end

  it 'saves its rights and keeps its name when a title is sent anyway' do
    patch organisation_role_path(organisation, guest, locale: 'de'),
          params: { role: { title: 'Kunden', description: 'Kundschaft' }, permissions: {} }

    expect(guest.reload.title).to eq(Role::GUEST_TITLE)
    expect(guest.description).not_to eq('Kundschaft')
  end

  it 'keeps a role that has members' do
    ActsAsTenant.with_tenant(organisation) { create(:membership, organisation: organisation, user: create(:user), role: guest) }

    delete organisation_role_path(organisation, guest, locale: 'de')

    expect(Role.unscoped.exists?(guest.id)).to be(true)
  end
end
