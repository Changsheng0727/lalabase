# frozen_string_literal: true

require 'rails_helper'

# What:  The notification preferences page leaves out the event types it has no
#        setting for (Notifications::Constants::PREFERENCE_HIDDEN_EVENT_TYPES).
# Type:  Request spec.
# Why:   NotificationPreference shares the PG enum notification_event_type with
#        Notification, so a new event type is a preference key at once. A post in
#        a conversation has no setting of its own yet: the page must not offer one.
RSpec.describe 'Notification preferences page, hidden event types', type: :request do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation))
    sign_in user
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  it 'offers every event type of the enum except conversation_posted' do
    expect(NotificationPreference.event_types.keys).to include('conversation_posted')

    get preferences_organisation_notifications_path(organisation)

    expect(response).to have_http_status(:ok)
    available = assigns(:available_event_types)
    expect(available).to include('index_completed', 'document_added')
    expect(available).not_to include('conversation_posted')
    expect(response.body).to include('preferences[index_completed][in_app][enabled]')
    expect(response.body).not_to include('preferences[conversation_posted]')
    label = I18n.t('activerecord.enums.notification.event_type.conversation_posted')
    expect(label).not_to include('translation missing')
    expect(response.body).not_to include(label)
  end

  it 'stores no setting for conversation_posted when a form names it' do
    patch preferences_organisation_notifications_path(organisation), params: {
      preferences: {
        'conversation_posted' => { 'in_app' => { 'enabled' => '0' }, 'email' => { 'enabled' => '1' } },
        'index_completed' => { 'in_app' => { 'enabled' => '0' }, 'email' => { 'enabled' => '1' } }
      }
    }

    expect(NotificationPreference.where(user: user, event_type: 'index_completed')).to exist
    expect(NotificationPreference.where(user: user, event_type: 'conversation_posted')).not_to exist
  end

  it 'stores no setting for conversation_posted when the form lists it among the submitted types' do
    patch preferences_organisation_notifications_path(organisation), params: {
      preferences: { 'index_completed' => { 'in_app' => { 'enabled' => '1' } } },
      submitted_event_types: %w[index_completed conversation_posted],
      submitted_channels: %w[in_app email]
    }

    expect(NotificationPreference.where(user: user, event_type: 'index_completed')).to exist
    expect(NotificationPreference.where(user: user, event_type: 'conversation_posted')).not_to exist
  end
end
