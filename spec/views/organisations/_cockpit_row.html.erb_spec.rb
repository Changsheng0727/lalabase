# frozen_string_literal: true

require 'rails_helper'

# One organisation row of the cockpit, drawn from the slice the cockpit's own
# summary builds and without a tenant, as on the page. A row about a
# conversation is titled by its event (NotificationPresenter#title), never by
# the conversation's title, and leads to the notification, not to the
# conversation.
RSpec.describe 'organisations/_cockpit_row', type: :view do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:recipient) { create(:user, organisation: organisation) }
  let(:author) { create(:user, organisation: organisation, first_name: 'Nina', last_name: 'Beispiel') }

  after { ActsAsTenant.current_tenant = nil }

  it 'lists a row about a conversation by its event, without its title and without a link to it' do
    row, conversation = conversation_notification_row(organisation: organisation, recipient: recipient, author: author)

    expect(row).to be_persisted
    expect(row.notifiable).to eq(conversation)
    expect(conversation.title).to eq('Budget Nord GmbH')

    slice = Dashboard::CrossOrgActionSummary.new(user: recipient).slices_by_org.fetch(organisation.id)
    expect(slice.notifications).to eq([row])
    cockpit_row = Dashboard::CockpitRows::Row.new(organisation: organisation, action_slice: slice, todos: [])

    ActsAsTenant.current_tenant = nil
    without_partial_double_verification do
      allow(view).to receive(:current_user).and_return(recipient)
    end
    render partial: 'organisations/cockpit_row',
           locals: { row: cockpit_row, detailed: true, member_counts: {}, show_actions: true, show_todos: true }

    expect(rendered).to include(I18n.t('notifications.titles.conversation_posted'))
    expect(rendered).to include(open_organisation_notification_path(organisation, row))
    expect_no_trace_of_conversation(rendered, conversation)
  end
end
