# frozen_string_literal: true

require 'rails_helper'

# The classic notification item (notifications/_notification with its message,
# type badge and target icon), drawn by the list of the notification center. A
# row about a conversation names neither the conversation's title (that is for
# the people in it) nor links to the conversation.
RSpec.describe 'notifications/_notification', type: :view do
  let(:organisation) { create(:organisation) }
  let(:recipient) { create(:user, organisation: organisation) }
  let(:author) { create(:user, organisation: organisation, first_name: 'Nina', last_name: 'Beispiel') }

  before do
    ActsAsTenant.current_tenant = organisation
    without_partial_double_verification do
      allow(view).to receive_messages(current_organisation: organisation, current_user: recipient)
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  it 'draws a row about a conversation without its title and without a link to it' do
    row, conversation = conversation_notification_row(organisation: organisation, recipient: recipient, author: author)

    expect(row).to be_persisted
    expect(row.notifiable).to eq(conversation)
    expect(conversation.title).to eq('Budget Nord GmbH')

    render partial: 'notifications/notification', locals: { notification: row }

    expect(rendered).to include("id=\"notification_#{row.id}\"")
    expect(rendered).to include('Nina Beispiel')
    expect_no_trace_of_conversation(rendered, conversation)
  end

  # A row that was brought back by a new message keeps its created_at
  # (RowEvents.reopen!); the item says when that message came.
  it 'says when the latest event happened for a row that was brought back' do
    row, = conversation_notification_row(organisation: organisation, recipient: recipient, author: author)
    row.update_columns(created_at: 3.days.ago, first_event_at: 2.minutes.ago, happened_at: 2.minutes.ago,
                       last_event_at: 2.minutes.ago)

    I18n.with_locale(:en) { render partial: 'notifications/notification', locals: { notification: row.reload } }

    expect(rendered).to include(I18n.t('notifications.item.time_ago', time: '2 minutes', locale: :en))
    expect(rendered).not_to include('3 days')
  end

  # The project a row names is its own (Notification#label_project), never one
  # reached through its subject: nothing asked whether this reader may see that one.
  describe 'the project of the target' do
    let(:own) { create(:project, organisation: organisation, name: 'Eigenes-Zebra') }
    let(:elsewhere) { create(:project, organisation: organisation, name: 'Anderswo-Okapi') }

    def ticket_row(project:, subject_project:)
      ticket = create(:ticket, project: subject_project, organisation: organisation, creator: author)
      create(:notification, recipient: recipient, organisation: organisation, actor: author, notifiable: ticket,
                            project: project, event_type: 'ticket_assigned', channel: 'in_app', state: 'queued')
    end

    it "names the row's own project" do
      render partial: 'notifications/notification', locals: { notification: ticket_row(project: own, subject_project: own) }

      expect(rendered).to include(I18n.t('notifications.item.in_project', project: 'Eigenes-Zebra'))
    end

    it 'names no project through the subject of a row that has none' do
      row = ticket_row(project: nil, subject_project: elsewhere)
      expect(row.notifiable.project.name).to eq('Anderswo-Okapi')

      render partial: 'notifications/notification', locals: { notification: row }

      expect(rendered).to include("id=\"notification_#{row.id}\"")
      expect(rendered).not_to include('Anderswo-Okapi')
    end
  end

  %i[de en].each do |locale|
    it "distinguishes conversation rows by their sender in the #{locale} accessible name" do
      other_author = create(:user, organisation: organisation, first_name: 'Tom', last_name: 'Muster')
      first, first_conversation = conversation_notification_row(organisation: organisation, recipient: recipient, author: author)
      second, second_conversation = conversation_notification_row(organisation: organisation, recipient: recipient, author: other_author)

      I18n.with_locale(locale) do
        render partial: 'notifications/notification', collection: [first, second]
        labels = Nokogiri::HTML.fragment(rendered).css('.notification-item').map { |node| node['aria-label'] }

        expect(labels).to eq([author, other_author].map do |sender|
          I18n.t('notifications.messages.conversation_posted', actor: sender.full_name)
        end)
      end
      expect_no_trace_of_conversation(rendered, first_conversation)
      expect_no_trace_of_conversation(rendered, second_conversation)
    end
  end
end
