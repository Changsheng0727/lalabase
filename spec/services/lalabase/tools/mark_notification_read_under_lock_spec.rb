# frozen_string_literal: true

require 'rails_helper'

# What: the MCP tool mark_notification_read writes through
#       Actors::ChangeNotificationRowState, under the row lock, as REST
#       mark_as_read does.
# Why:  the tool looked the row up, checked "archived" on that copy and wrote
#       later. An archive that committed in between (through REST or the web)
#       was written over with "read", and the row came back into the inbox.
# How:  the archive lands after the tool's lookup, by wrapping
#       Notifications::InboxQuery.row.
RSpec.describe Lalabase::Tools::MarkNotificationRead, 'under the row lock' do
  let(:user) { create(:user) }
  let(:organisation) { create(:organisation) }
  let(:token) { create(:personal_access_token, user: user, organisations: [organisation]) }
  let(:context) do
    Lalabase::Tools::Context.new(actor: user, reach: token.reach, authorization: Lalabase::Tools::AuthorizationRecorder.new)
  end
  let(:notification) do
    ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: user, organisation: organisation, state: 'queued')
    end
  end

  before { make_token_owner_a_member(user, organisation) }

  after { ActsAsTenant.current_tenant = nil }

  def run
    described_class.execute(args: { notification_id: notification.id }, context: context)
  end

  def state_now
    ActsAsTenant.without_tenant { Notification.where(id: notification.id).pick(:state) }
  end

  it 'leaves the row archived and refuses when an archive lands after the lookup' do
    allow(Notifications::InboxQuery).to receive(:row).and_wrap_original do |original, **args|
      original.call(**args).tap do
        ActsAsTenant.with_tenant(organisation) { Notification.find(notification.id).archive! }
      end
    end

    result = run

    expect(state_now).to eq('archived')
    expect(result.error).to match(/archived/)
  end

  it 'answers not found when the row leaves the reach after the lookup' do
    allow(Notifications::InboxQuery).to receive(:row).and_wrap_original do |original, **args|
      original.call(**args).tap do
        ActsAsTenant.with_tenant(organisation) { Notification.find(notification.id).update!(recipient: create(:user)) }
      end
    end

    result = run

    expect(result.content).to eq("No notification found for #{notification.id}.")
    expect(state_now).to eq('queued')
  end

  it 'marks the row read when nothing else runs (the counterpart of the races above)' do
    expect(JSON.parse(run.content)).to include('id' => notification.id, 'state' => 'read')
    expect(state_now).to eq('read')
  end
end
