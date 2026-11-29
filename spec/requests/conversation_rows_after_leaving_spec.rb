# frozen_string_literal: true

require 'rails_helper'

# What:  the pages of the inbox for a row about a conversation its recipient no
#        longer reads (the participant row is gone): the inbox of the
#        organisation and the inbox above the organisations do not list it, a
#        kept address of the row (open, show, the lane) answers like a missing
#        one, and no action on the kept id changes it. Beside each: the same
#        request while the person still takes part.
# Why:   the rule is Notification.readable (conversation_row_access_spec.rb
#        asks every reader); this file asks the doors a browser uses, with the
#        ids and the links somebody kept from before.
RSpec.describe 'Inbox pages for a conversation row after leaving', :ci_guard, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:reader) { create(:user, first_name: 'Lea', last_name: 'Leserin') }
  let(:author) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:label) { I18n.t('views.organisations.notifications.event_short.conversation_posted') }

  let!(:row_and_conversation) do
    Prosopite.pause do
      ActsAsTenant.with_tenant(organisation) do
        role = create(:admin_role, organisation: organisation)
        [reader, author].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
      end
      conversation_notification_row(organisation: organisation, recipient: reader, author: author)
    end
  end
  let(:row) { row_and_conversation.first }
  let(:conversation) { row_and_conversation.last }

  before do
    Prosopite.pause
    sign_in reader
    ActsAsTenant.current_tenant = organisation
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def leave!
    ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id).delete_all
  end

  def listed?(body)
    Nokogiri::HTML(body).at_css("[data-notification-id='#{row.id}']").present?
  end

  # An admin of the account (the role of both people) reads nothing by the role.
  it 'starts from an account admin who takes part' do
    expect(Membership.find_by!(user_id: reader.id, organisation_id: organisation.id).role.title).to eq('account_admin')
    expect(conversation.visible_to?(reader)).to be true
  end

  describe 'the inbox of the organisation' do
    def inbox
      get organisation_notifications_path(organisation, state_filters: %w[read unread])
      expect(response).to have_http_status(:ok)
      response.body
    end

    it 'lists the row of a participant' do
      expect(listed?(inbox)).to be true
    end

    it 'does not list it after the person left, and counts nothing' do
      leave!

      body = inbox

      expect(listed?(body)).to be false
      expect(body).not_to include(row.id)
      expect(reader.unread_notifications_count(organisation)).to eq(0)
    end
  end

  # The list of that page reads in a repeatable-read transaction of its own.
  describe 'the inbox above the organisations', :real_transactions do
    # With one organisation the address leads to that organisation's inbox.
    before do
      second = create(:organisation, name: 'Süd GmbH')
      ActsAsTenant.with_tenant(second) { create(:membership, user: reader, organisation: second, active: true) }
    end

    def inbox
      get all_inboxes_path(state_filters: %w[read unread])
      expect(response).to have_http_status(:ok)
      response.body
    end

    it 'lists the row of a participant' do
      expect(listed?(inbox)).to be true
    end

    it 'does not list it after the person left' do
      leave!

      body = inbox

      expect(listed?(body)).to be false
      expect(body).not_to include(row.id)
    end

    it 'answers a row action on the kept id like a missing row' do
      leave!

      patch all_inbox_mark_read_path(row.id), headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:not_found)
      expect(row.reload.state).to eq('queued')
    end
  end

  describe 'a kept address of the row' do
    it 'opens for a participant' do
      get open_organisation_notification_path(organisation, row)

      expect(response).to have_http_status(:see_other)
      expect(flash[:alert]).to be_nil
    end

    it 'refuses the open address after the person left, names nothing and reads nothing' do
      leave!

      get open_organisation_notification_path(organisation, row)

      expect(response).to have_http_status(:found)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
      expect(response.location).not_to include(conversation.id)
      expect(row.reload).to have_attributes(state: 'queued', read_at: nil)
    end

    it 'answers the show address and every row action like a missing row' do
      leave!

      get organisation_notification_path(organisation, row)
      expect(response).to have_http_status(:not_found)

      %i[mark_read mark_unread archive unarchive].each do |action|
        # A request that ended in an error page leaves the test session signed out.
        sign_in reader
        patch public_send(:"#{action}_organisation_notification_path", organisation, row),
              headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
        expect(response).to have_http_status(:not_found), "#{action} answered #{response.status}"
      end
      expect(row.reload).to have_attributes(state: 'queued', read_at: nil, archived_at: nil)
    end

    it 'draws no lane for the kept id' do
      leave!

      get organisation_notifications_path(organisation, state_filters: %w[read unread], notification: row.id),
          headers: { 'Turbo-Frame' => 'ticket_pane' }

      expect(response.body).not_to include(row.id)
      expect(response.body).not_to include(conversation.id)
      expect(response.body).not_to include(conversation.title)
    end
  end

  it 'gives the row back when the person takes part again' do
    leave!
    get organisation_notifications_path(organisation, state_filters: %w[read unread])
    expect(listed?(response.body)).to be false

    create(:conversation_participant, conversation: conversation, organisation: organisation, user: reader)
    get organisation_notifications_path(organisation, state_filters: %w[read unread])

    expect(listed?(response.body)).to be true
    expect(Nokogiri::HTML(response.body).at_css("[data-notification-id='#{row.id}'] .inbox-row__title").text.strip).to eq(label)
  end
end
