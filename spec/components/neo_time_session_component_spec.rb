# frozen_string_literal: true

require 'rails_helper'

# The card's edit and delete buttons had German tooltips typed into the
# template, so an English page said "Zeitsession bearbeiten".
RSpec.describe NeoTimeSessionComponent, type: :component do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:user) { create(:user) }
  let(:time_session) do
    create(:time_session, project: project, organisation: organisation, creator: user,
                          duration: 30, occurred_on: 2.days.ago)
  end

  before do
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: user, organisation: organisation)
  end

  after { ActsAsTenant.current_tenant = nil }

  %i[de en].each do |locale|
    it "words the card's edit and delete tooltips in #{locale}" do
      I18n.with_locale(locale) do
        render_inline(described_class.new(time_session: time_session, current_user: user, project: project))

        scope = 'views.organisations.time_sessions.time_session'
        expect(page).to have_css("button[title='#{I18n.t("#{scope}.edit_tooltip")}']")
        expect(page).to have_css("button[title='#{I18n.t("#{scope}.delete_tooltip")}']")
      end
    end
  end
end
