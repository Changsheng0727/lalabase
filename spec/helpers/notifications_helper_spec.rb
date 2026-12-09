# frozen_string_literal: true

require 'rails_helper'

# The addresses a notification row leads to. A row about a conversation leads
# to the notification's own address or to the start page of its organisation,
# never to the conversation: there is no page for it, and the row carries no
# address of one. Asked of this module's methods by name: ApplicationHelper
# defines a notification_target_path of its own.
RSpec.describe NotificationsHelper, type: :helper do
  let(:organisation) { create(:organisation) }
  let(:recipient) { create(:user, organisation: organisation) }
  let(:author) { create(:user, organisation: organisation, first_name: 'Nina', last_name: 'Beispiel') }

  def call(name, *args, **options)
    ActsAsTenant.with_tenant(organisation) do
      described_class.instance_method(name).bind_call(helper, *args, **options)
    end
  end

  it 'leads a row about a conversation to no address of the conversation' do
    row, conversation = conversation_notification_row(organisation: organisation, recipient: recipient, author: author)

    expect(row).to be_persisted
    expect(row.notifiable).to eq(conversation)
    expect(conversation.title).to eq('Budget Nord GmbH')

    target = call(:notification_target_path, row)
    deeplink = call(:notification_deeplink_path, row, source: 'inbox')
    deeplink_url = call(:notification_deeplink_url, row, source: 'inbox')

    expect(target).to eq(organisation_root_path(organisation_id: organisation.id))
    expect(deeplink).to eq(open_organisation_notification_path(organisation.id, row, source: 'inbox'))
    expect(deeplink_url).to end_with(deeplink)
    [target, deeplink, deeplink_url].each { |address| expect_no_trace_of_conversation(address, conversation) }
  end

  # A request to hand over (Conversations::HandoverRequest) leads to the handover list
  # while conversations are on in its organisation, and is a plain row without them.
  it 'leads a request to hand over to the handover list while conversations are on' do
    row = ActsAsTenant.with_tenant(organisation) do
      create(:notification, organisation: organisation, recipient: recipient, notifiable: organisation, project: nil,
                            event_type: Notifications::Constants::EVENT_TYPE_SYSTEM_MESSAGE,
                            payload: { 'action' => Conversations::HandoverRequest::ACTION })
    end

    organisation.update!(conversations_enabled: true)
    expect(call(:notification_target_path, row)).to eq(organisation_conversations_path(organisation.id, handover: '1'))

    organisation.update!(conversations_enabled: false)
    expect(call(:notification_target_path, row)).not_to include('handover')
  end

  # "<actor> · <project>" of a row in an overview widget. Each part drops out when absent (system
  # events have no actor; some events carry no project), so the dot never dangles. The project is
  # the one the row may be labelled with (Notification#label_project).
  describe '#notification_context_label' do
    it 'joins actor and project with a dot separator' do
      notification = instance_double(Notification, actor: author,
                                                   label_project: instance_double(Project, name: 'Projekt Alpha'))
      expect(call(:notification_context_label, notification)).to eq("#{helper.viewer_display_name(author)} · Projekt Alpha")
    end

    it 'drops the actor for a system event (no actor), keeping just the project' do
      notification = instance_double(Notification, actor: nil,
                                                   label_project: instance_double(Project, name: 'Projekt Alpha'))
      expect(call(:notification_context_label, notification)).to eq('Projekt Alpha')
    end

    it 'is blank when neither actor nor project is present (no dangling separator)' do
      notification = instance_double(Notification, actor: nil, label_project: nil)
      expect(call(:notification_context_label, notification)).to eq('')
    end
  end
end
