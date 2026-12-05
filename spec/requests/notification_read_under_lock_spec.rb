# frozen_string_literal: true

require 'rails_helper'

# What: the two single-row reads of the web (#show, the single branch of
#       #mark_group_read) decide on the row under its lock.
# Why:  both looked the row up before they wrote. An archive that committed in
#       between (from another tab, or through the API) was written over with
#       "read": the row came back into the inbox with archived_at still set.
# How:  the archive lands while the request runs, after the row was loaded and
#       before it is marked, by wrapping Inbox::ListedElsewhere.row?, which both
#       actions ask in between.
RSpec.describe 'web reads of one notification under its lock', type: :request do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:notification) do
    ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: reader, organisation: organisation, state: 'queued')
    end
  end

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: reader, organisation: organisation, role: create(:admin_role, organisation: organisation),
                          active: true)
    end
    sign_in reader
  end

  after { ActsAsTenant.current_tenant = nil }

  def state_now
    ActsAsTenant.without_tenant { Notification.where(id: notification.id).pick(:state) }
  end

  # #show fails after the mark: it asks Notification#action_url, which does not
  # exist (a fault of its own, older than this spec). This spec reads the state
  # the mark left, so it lets exactly that error pass.
  def visit_show
    get organisation_notification_path(organisation, notification)
  rescue NoMethodError => e
    raise unless e.name == :action_url
  end

  def archive_meanwhile
    archived = false
    allow(Inbox::ListedElsewhere).to receive(:row?).and_wrap_original do |original, *args, **kwargs|
      unless archived
        archived = true
        ActsAsTenant.with_tenant(organisation) { Notification.find(notification.id).archive! }
      end
      original.call(*args, **kwargs)
    end
  end

  it 'leaves the row archived when an archive lands while #show reads it' do
    archive_meanwhile

    visit_show

    expect(state_now).to eq('archived')
  end

  it 'leaves the row archived when an archive lands while #mark_group_read marks it' do
    archive_meanwhile

    patch mark_group_read_organisation_notification_path(organisation, notification),
          headers: { 'Accept' => 'application/json' }

    expect(state_now).to eq('archived')
  end

  it 'marks an unread row read when nothing else runs (the counterpart of the races above)' do
    visit_show
    expect(state_now).to eq('read')
  end
end
