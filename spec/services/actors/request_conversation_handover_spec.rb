# frozen_string_literal: true

require 'rails_helper'

# What:  "Um Übergabe bitten" writes one row into the member's inbox: a system
#        message from the admin, its subject the organisation, no project, the
#        action in its payload (Conversations::HandoverRequest). At most one a day
#        per admin and member; the row is announced after the commit.
# Why:   the admin must not learn whether the member has conversations, so the
#        row holds nothing of one, and a second request answers like the first.
RSpec.describe Actors::RequestConversationHandover, :ci_guard do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let!(:ada) { person(admin_role) }
  let!(:eva) { person(admin_role) }
  let!(:ben) { person(member_role) }
  let!(:conversation) do
    in_org do
      Actors::StartConversation.call(
        organisation: organisation, current_user: eva,
        params: { title: 'Budget-Giraffe', body: 'Bitte prüfen.', recipient_ids: [ben.id] }
      ).then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def person(role)
    user = create(:user)
    in_org { create(:membership, user: user, organisation: organisation, role: role, active: true) }
    user
  end

  def membership_of(user) = in_org { Membership.find_by!(user_id: user.id, organisation_id: organisation.id) }
  def request(member = ben, by: ada) = described_class.call(membership: membership_of(member), current_user: by)
  def rows = in_org { Notification.where(notifiable_type: 'Organisation').order(:created_at).to_a }

  it 'writes one row with exactly the fields of a request' do
    freeze_time do
      expect(request).to be_success

      row = rows.sole
      expect(row).to have_attributes(
        organisation_id: organisation.id, recipient_id: ben.id, actor_id: ada.id,
        notifiable_type: 'Organisation', notifiable_id: organisation.id, project_id: nil,
        event_type: 'system_message', channel: 'in_app', priority: 'normal', state: 'queued',
        score: Notifications::ScoreCalculator::DEFAULT_EVENT_SCORE, group_count: 1,
        group_key: "conversation_handover_requested:#{organisation.id}",
        first_event_at: Time.current, happened_at: Time.current, last_event_at: Time.current,
        payload: { 'action' => 'conversation_handover_requested' }
      )
      expect(Conversations::HandoverRequest.row?(row)).to be true
    end
  end

  it 'holds no id of a conversation anywhere in the row' do
    request
    row = rows.sole

    expect(row.attributes.values.map(&:to_s).join(' ')).not_to include(conversation.id)
    expect(row.attributes.values.map(&:to_s).join(' ')).to include(organisation.id)
    expect(row.payload.keys).to eq(['action'])
  end

  it 'writes nothing for a second request the same day and still succeeds' do
    expect(request).to be_success
    expect(request).to be_success

    expect(rows.size).to eq(1)
  end

  # Two requests at once: the second does not see the first row when it asks, and
  # meets it at the check of the model (the first committed in between) or at the
  # unique index (both wrote at once). Either way the request is done already.
  it 'succeeds without a second row when a raced request meets the row at the check of the model' do
    expect(request).to be_success
    allow_any_instance_of(described_class).to receive(:written_today?).and_return(false)

    expect(request).to be_success
    expect(rows.size).to eq(1)
  end

  it 'succeeds without a second row when a raced request meets the row at the unique index, and goes on' do
    expect(request).to be_success
    allow_any_instance_of(described_class).to receive(:written_today?).and_return(false)
    allow_any_instance_of(Notification).to receive(:valid?).and_return(true)

    expect(request).to be_success
    expect(rows.size).to eq(1)
  end

  it 'fails, writing nothing, where the row is refused for another reason than the row of today' do
    allow_any_instance_of(Notification).to receive(:valid?) do |row|
      row.errors.add(:recipient, :blank)
      false
    end

    result = request
    expect(result).not_to be_success
    expect(result.code).to eq(:validation_failed)
    expect(rows).to be_empty
  end

  it 'writes one more row for another admin and for the next day' do
    request
    expect(request(by: eva)).to be_success
    expect(rows.map(&:actor_id)).to eq([ada.id, eva.id])

    travel_to(1.day.from_now) { expect(request).to be_success }
    expect(rows.map(&:actor_id)).to eq([ada.id, eva.id, ada.id])
  end

  # The day of the fingerprint is the date of the application (Date.current).
  it 'counts the day by the date of the application, not by 24 hours' do
    travel_to(Time.zone.parse('2026-12-09 23:50')) { request }
    travel_to(Time.zone.parse('2026-12-10 00:10')) { expect(request).to be_success }
    travel_to(Time.zone.parse('2026-12-10 23:00')) { expect(request).to be_success }

    expect(rows.size).to eq(2)
  end

  it 'refuses what the policy refuses and writes nothing, beside a request it lets through' do
    expect(request(ben, by: eva)).to be_success

    expect(request(eva, by: ben)).not_to be_success # no admin
    expect(request(ada, by: ada)).not_to be_success # oneself
    in_org { membership_of(ben).update!(active: false) }
    expect(request(ben, by: ada)).not_to be_success # deactivated
    expect(rows.size).to eq(1)
  end

  # The policy is asked again under a lock of the member's row: a deactivation that
  # committed after the caller found the membership (the record it hands in still
  # says active) is seen, and nobody who reads nothing any more gets a request.
  it 'refuses a member deactivated after the caller found the membership, writing nothing' do
    found = membership_of(ben)
    in_org { Membership.where(id: found.id).update_all(active: false) }

    result = described_class.call(membership: found, current_user: ada)

    expect(result).not_to be_success
    expect(result.code).to eq(:forbidden)
    expect(rows).to be_empty
    expect(request(eva)).to be_success # the same door, for an active member
    expect(rows.map(&:recipient_id)).to eq([eva.id])
  end

  # Removed in the same moment (another admin, the members page): the row the caller
  # found is gone under the lock, and that is a refusal like any other, not an error.
  it 'refuses a member removed after the caller found the membership, writing nothing' do
    found = membership_of(ben)
    in_org { Membership.where(id: found.id).delete_all }

    result = described_class.call(membership: found, current_user: ada)

    expect(result).not_to be_success
    expect(result.code).to eq(:forbidden)
    expect(rows).to be_empty
  end

  it 'announces the row after the commit' do
    allow(Notifications::AnnounceRows).to receive(:call)

    request

    expect(Notifications::AnnounceRows).to have_received(:call).with(rows: [rows.sole], organisation: organisation)
  end

  it 'answers a written request as written when the announcement fails on its way, and reports it' do
    allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)
    allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, row, **options|
      original.call(row, **options).tap do |service|
        allow(service).to receive(:broadcast_creation).and_raise(ActiveRecord::ConnectionNotEstablished, 'queue database away')
      end
    end
    allow(Rails.error).to receive(:report)

    result = request

    expect(result).to be_success
    expect(rows.size).to eq(1)
    expect(Rails.error).to have_received(:report)
      .with(an_instance_of(ActiveRecord::ConnectionNotEstablished), hash_including(handled: true))
  end
end
