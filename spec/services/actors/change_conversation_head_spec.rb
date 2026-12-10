# frozen_string_literal: true

require 'rails_helper'

# What:  the title and the project label of a conversation
#        (Actors::ChangeConversationHead), with the label by Conversations::Label.
# Why:   the label is somebody's and gives no right: a reader labels only with a
#        project they may see that is not archived, sends the label there is back
#        unchanged (archived or not), and leaves a label they cannot see alone.
#        The read rule is asked again under the conversation row lock, so a
#        participation that ended meanwhile changes nothing.
# How:   the actor called directly; the doors are in
#        spec/requests/organisations/conversation_head_spec.rb.
RSpec.describe Actors::ChangeConversationHead, :ci_guard, type: :service do
  let(:organisation) { create(:organisation) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:project) { create(:project, organisation: organisation, name: 'Relaunch-Zebra') }
  let(:other_project) { create(:project, organisation: organisation, name: 'Intern-Okapi') }
  let(:closed_project) { create(:project, organisation: organisation, name: 'Alt-Tapir', archived_at: 1.day.ago) }
  let(:admin) { member_of(admin_role) }
  let(:reader) { member_of(member_role, projects: [project]) }
  let(:conversation) { create(:conversation, creator: admin, project: project, title: 'Budget-Giraffe') }

  before do
    ActsAsTenant.current_tenant = organisation
    [admin, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
  end

  after { ActsAsTenant.current_tenant = nil }

  def member_of(role, projects: [])
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    projects.each do |each_project|
      create(:project_permission, user: user, project: each_project, tickets_access: 'read_write',
                                  notes_access: 'read_write', documents_access: 'read_write')
    end
    user
  end

  def change(changes, as: reader)
    described_class.call(conversation: Conversation.find(conversation.id), changes: changes, current_user: as)
  end

  def current = Conversation.find(conversation.id)

  it 'changes only what was sent' do
    expect(change({ title: 'Neuer Name' })).to be_success
    expect(current).to have_attributes(title: 'Neuer Name', project_id: project.id)

    expect(change({ project_id: '' })).to be_success
    expect(current).to have_attributes(title: 'Neuer Name', project_id: nil)
  end

  it 'refuses a project the reader may not see and an archived one, with one answer, and changes nothing' do
    # Prosopite reads the loop of this example as an N+1; each call is a request of its own.
    answers = Prosopite.pause do
      [[other_project.id, reader], [closed_project.id, admin]].map do |id, as|
        result = change({ project_id: id, title: 'Nicht gespeichert' }, as: as)
        [result.success?, result.code, result.errors]
      end
    end

    expect(answers.uniq).to eq([[false, :invalid_project, [I18n.t('services.actors.conversations.invalid_project')]]])
    expect(current).to have_attributes(title: 'Budget-Giraffe', project_id: project.id)
  end

  it 'takes the archived label there is back unchanged, and lets it be replaced' do
    current.update_columns(project_id: closed_project.id)

    expect(change({ project_id: closed_project.id, title: 'Alt' }, as: admin)).to be_success
    expect(current).to have_attributes(title: 'Alt', project_id: closed_project.id)

    expect(change({ project_id: project.id }, as: admin)).to be_success
    expect(current.project_id).to eq(project.id)
  end

  it 'refuses a participant who left, under the lock, and changes nothing' do
    allow_any_instance_of(Conversation).to receive(:lock!).and_wrap_original do |original, *args|
      ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id).delete_all
      original.call(*args)
    end

    result = change({ title: 'Zu spät' })

    expect(result.code).to eq(:forbidden)
    expect(current.title).to eq('Budget-Giraffe')
  end

  it 'changes a conversation whose mark is set, as without it, and leaves the mark' do
    marked_at = 1.day.ago.change(usec: 0)
    conversation.update_columns(frozen_at: marked_at)

    expect(change({ title: 'Neu', project_id: '' })).to be_success
    expect(Conversation.find(conversation.id)).to have_attributes(title: 'Neu', project_id: nil, frozen_at: marked_at)
  end

  it 'answers a title the model refuses with its reason' do
    result = change({ title: 'x' * (Conversation::MAX_TITLE_LENGTH + 1) })

    expect(result.code).to eq(:validation_failed)
    expect(current.title).to eq('Budget-Giraffe')
  end
end
