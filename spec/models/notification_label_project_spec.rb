# frozen_string_literal: true

require 'rails_helper'

# What:  the project a surface names beside a notification row is the row's own
#        project (Notification#label_project), never one reached through the
#        row's subject, and none at all for a row about a conversation.
# Why:   Notification.readable measures a row by ITS project, so whoever gets
#        the row may read that one. A project reached through the subject
#        (`notifiable.project`) was never measured for this reader. For a
#        conversation it is a label its creator put on it: a participant may
#        have no right on that project, and until 2026-11-30 the card a new row
#        is broadcast as, the classic list item and the head of a mail named it.
#        The surfaces are held in their own specs: neo_notification_card_component_spec.rb,
#        neo_inbox_master_item_component_spec.rb, views/notifications/_notification.html.erb_spec.rb,
#        mailers/notification_mailer_spec.rb, requests/api/conversation_notifications_spec.rb.
RSpec.describe Notification, '#label_project', :ci_guard do
  let(:organisation) { create(:organisation) }
  let(:recipient) { create(:user, email: 'reader@example.com') }
  let(:author) { create(:user) }
  let(:own) { create(:project, organisation: organisation, name: 'Eigenes-Zebra') }
  let(:elsewhere) { create(:project, organisation: organisation, name: 'Anderswo-Okapi') }

  before { ActsAsTenant.current_tenant = organisation }
  after  { ActsAsTenant.current_tenant = nil }

  def ticket_row(project:, subject_project:)
    ticket = create(:ticket, project: subject_project, organisation: organisation, creator: author)
    create(:notification, recipient: recipient, organisation: organisation, actor: author, notifiable: ticket,
                          project: project, event_type: 'ticket_assigned', channel: 'in_app', state: 'queued')
  end

  def labelled_conversation_row
    row, conversation = conversation_notification_row(organisation: organisation, recipient: recipient, author: author)
    conversation.update!(project: elsewhere)
    [row.reload, conversation]
  end

  it "is the row's own project" do
    expect(ticket_row(project: own, subject_project: own).label_project).to eq(own)
  end

  it "stays the row's own project where the subject stands in another one" do
    expect(ticket_row(project: own, subject_project: elsewhere).label_project).to eq(own)
  end

  it 'is nil for a row without a project, whatever project its subject has' do
    row = ticket_row(project: nil, subject_project: elsewhere)

    expect(row.notifiable.project).to eq(elsewhere)
    expect(row.label_project).to be_nil
  end

  it 'is nil for a row about a conversation labelled with a project' do
    row, conversation = labelled_conversation_row

    expect(conversation.project).to eq(elsewhere)
    expect(row.label_project).to be_nil
  end

  # A row about a conversation that named a project of its own would still
  # name none: the writer sets none, and the rule does not hang on that.
  it 'is nil for a row about a conversation even where the row names a project' do
    row, = labelled_conversation_row
    row.update_columns(project_id: own.id)

    expect(row.reload.project).to eq(own)
    expect(row.label_project).to be_nil
  end
end
