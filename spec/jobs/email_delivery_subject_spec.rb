# frozen_string_literal: true

require 'rails_helper'

# The subject a delivered notification mail carries. Until 2026-12-07 the job wrote it from
# English constants (EMAIL_SUBJECT_TEMPLATES) and handed it to the mailer, which used it
# over its own translated one: a German reader got an English subject over a German letter.
# The mailer is now the one owner: the subject
# is translated in the recipient's language and names what the mail is about.
RSpec.describe EmailDeliveryJob, 'the subject of a delivered mail', type: :job do
  let(:organisation) { create(:organisation, email_subject_prefix: 'ACME') }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let(:ticket) do
    ActsAsTenant.with_tenant(organisation) do
      create(:ticket, project: project, organisation: organisation, title: 'Fix login bug')
    end
  end

  before { ActionMailer::Base.deliveries.clear }

  def delivered_subject(language, event_type)
    recipient = create(:user, language_preference: language)
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: recipient, organisation: organisation,
                          role: create(:admin_role, organisation: organisation))
    end
    row = ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: recipient, organisation: organisation, project: project,
                            notifiable: ticket, event_type: event_type, channel: 'email')
    end
    described_class.new.perform(row.id)
    ActionMailer::Base.deliveries.last&.subject
  end

  {
    'de' => { 'ticket_assigned' => '[ACME] Ticket zugewiesen: Fix login bug',
              'ticket_commented' => '[ACME] Neuer Kommentar zu Fix login bug' },
    'en' => { 'ticket_assigned' => '[ACME] Ticket assigned: Fix login bug',
              'ticket_commented' => '[ACME] New comment on Fix login bug' }
  }.each do |language, subjects|
    subjects.each do |event_type, expected|
      it "writes the #{event_type} subject in #{language}" do
        expect(I18n.with_locale(language == 'de' ? :en : :de) { delivered_subject(language, event_type) })
          .to eq(expected)
      end
    end
  end

  it 'leaves the title out where the mail is about no titled record' do
    organisation.update!(email_subject_prefix: nil)
    ticket
    allow_any_instance_of(Ticket).to receive(:title).and_return(nil)

    expect(delivered_subject('en', 'ticket_assigned')).to eq('Ticket assigned')
  end

  # What a subject names: the record of the mail, or nothing. Until 2026-12-07 the job wrote
  # English placeholders ("ticket", "unknown", "item") where a title was missing.
  describe 'the title in a subject' do
    let(:mailer) { NotificationMailer.new }

    def title_of(record) = mailer.send(:subject_title, record)

    it 'names a ticket, a project, a note and a repository by their own field' do
      ActsAsTenant.with_tenant(organisation) do
        project.update!(name: 'Website Redesign')
        note = create(:note, project: project, organisation: organisation, title: 'Kickoff Notes', content: 'Hello')

        expect([title_of(ticket), title_of(project), title_of(note)])
          .to eq(['Fix login bug', 'Website Redesign', 'Kickoff Notes'])
      end
    end

    it 'reads through a notification to what it is about' do
      nested = ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: create(:user), organisation: organisation, notifiable: ticket,
                              event_type: 'ticket_assigned', channel: 'email')
      end

      expect(title_of(nested)).to eq('Fix login bug')
    end

    it 'names nothing for a missing record, an untitled document or a record of another kind' do
      document = ActsAsTenant.with_tenant(organisation) { Document.new }

      expect([title_of(nil), title_of(document), title_of(Object.new)]).to eq([nil, nil, nil])
    end

    it 'never names a conversation' do
      conversation = ActsAsTenant.with_tenant(organisation) { Conversation.new(title: 'Vertrag Müller') }

      expect(title_of(conversation)).to be_nil
    end
  end
end
