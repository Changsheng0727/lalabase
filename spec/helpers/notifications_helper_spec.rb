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
end
