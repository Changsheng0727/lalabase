# frozen_string_literal: true

require 'rails_helper'

# What:  opening a notification row about a conversation through its own address
#        (NotificationsController#open, the "open the full view" link of the inbox lane,
#        the cockpit and every deep link) leaves the row unread.
# Type:  Request spec.
# Why:   a conversation row is read only as far as its reader was shown, and only
#        Actors::MarkConversationRead knows what was shown. The address of a row shows
#        no message, so it must not read the row: with conversations switched off (as
#        here) it leads to the organisation's inbox, switched on to the conversation,
#        whose page says what it showed (spec/requests/organisations/conversations_spec.rb,
#        "from the inbox"). Rows about other things still read as before.
RSpec.describe 'Opening a conversation row', :ci_guard, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    role = create(:admin_role, organisation: organisation)
    [reader, author].each { |user| create(:membership, user: user, organisation: organisation, role: role) }
    sign_in reader
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  it 'leaves the row unread and leads to the start page' do
    row, conversation = conversation_notification_row(organisation: organisation, recipient: reader, author: author)
    expect(row.notifiable).to eq(conversation)
    expect(row.reload.state).to eq('queued')

    get open_organisation_notification_path(organisation, row)

    expect(response).to have_http_status(:see_other)
    expect(response.location).not_to include(conversation.id)
    expect(row.reload.state).to eq('queued')
    expect(row.read_at).to be_nil
  end

  # The show action of a single row: nothing links to it, and it raises after
  # its read (Notification has no action_url). The row of a conversation is not
  # read on the way.
  it 'leaves the row unread on the show address too' do
    row, conversation = conversation_notification_row(organisation: organisation, recipient: reader, author: author)
    expect(row.notifiable).to eq(conversation)
    expect(row.reload.state).to eq('queued')

    begin
      get organisation_notification_path(organisation, row)
    rescue NoMethodError
      nil
    end

    expect(row.reload.state).to eq('queued')
  end

  it 'still reads a row about a project' do
    project = create(:project, organisation: organisation)
    other = create(:notification, recipient: reader, organisation: organisation, notifiable: project, project: project,
                                  event_type: 'project_announcement', channel: 'in_app', state: 'queued')
    expect(other.reload.state).to eq('queued')

    get open_organisation_notification_path(organisation, other)

    expect(other.reload.state).to eq('read')
  end
end
