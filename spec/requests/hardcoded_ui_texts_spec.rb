# frozen_string_literal: true

require 'rails_helper'

# Texts that were typed into templates and controllers instead of read from the
# locale files, so an English page showed them in German. Each example looks at
# the page in both languages: German keeps its words, English gets its own.
RSpec.describe 'Formerly hardcoded interface texts', type: :request do
  let(:organisation) { create(:organisation) }
  let(:admin) { create(:user) }
  let(:project) { create(:project, organisation: organisation) }

  before do
    ActsAsTenant.current_tenant = organisation
    create(:membership, organisation: organisation, user: admin, role: create(:admin_role, organisation: organisation))
  end

  after { ActsAsTenant.current_tenant = nil }

  def page_in(locale)
    admin.update!(language_preference: locale.to_s)
    sign_in admin
    yield
    Nokogiri::HTML(response.body)
  end

  { de: { apply: 'Anwenden', close: 'Schließen', color: 'Farbe wählen',
          toggle: 'System-Funktionen ein- oder ausblenden' },
    en: { apply: 'Apply', close: 'Close', color: 'Choose colour',
          toggle: 'Show or hide system functions' } }.each do |locale, words|
    context "in #{locale}" do
      it 'words the phone filter drawer of the time list' do
        create(:time_session, project: project, organisation: organisation, creator: admin,
                              duration: 30, occurred_on: Date.current)
        html = page_in(locale) { get organisation_time_sessions_path(organisation) }

        expect(response).to have_http_status(:ok)
        apply = html.css('button[data-action="click->mobile-filter-drawer#close"]').map { |b| b.text.strip }
        expect(apply).to include(words[:apply])
        expect(html.css('button[data-action="click->mobile-filter-drawer#close"]').map { |b| b['aria-label'] })
          .to include(words[:close])
      end

      it 'names the close button of the new filter form' do
        html = page_in(locale) { get new_organisation_smart_folder_path(organisation, modal: 1) }

        expect(response).to have_http_status(:ok)
        expect(html.css('[data-smart-folder-modal-target="closeButton"] .sr-only').map(&:text)).to include(words[:close])
      end

      it 'words the tooltips of the field form' do
        html = page_in(locale) do
          get new_organisation_project_ticket_attribute_definition_path(organisation, project)
        end

        expect(response).to have_http_status(:ok)
        expect(html.css('[data-attribute-form-target="systemFunctionsToggle"]').map { |b| b['title'] })
          .to eq([words[:toggle]])
        expect(html.css('input[type="color"]').map { |i| i['title'] }.uniq).to eq([words[:color]])
      end
    end
  end

  it 'reports a removed member in the language of the admin' do
    member = create(:user, first_name: 'Anna', last_name: 'Berg')
    membership = create(:membership, organisation: organisation, user: member,
                                     role: create(:role, organisation: organisation))

    page_in(:en) { delete organisation_membership_path(organisation, membership) }

    expect(flash[:notice]).to start_with('Anna Berg was removed from the organisation.')
    expect(flash[:notice]).not_to match(/wurde|Organisationen/)
  end
end
