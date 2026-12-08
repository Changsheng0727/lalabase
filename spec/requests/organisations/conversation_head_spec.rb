# frozen_string_literal: true

require 'rails_helper'

# What:  the "···" of an open conversation and what it changes: the title and the
#        project label (one update of the conversation), the person's own mute and
#        archive, and the lists that leave an archived conversation out ("Alle")
#        or list it alone ("Archiviert"), in an organisation and above them.
# Why:   each of these is a door to a conversation. Pinned for each:
#        * the door is found through the read rule: whoever does not take part
#          (an account admin, a member with every right on the labelled project)
#          gets the 404 of a conversation that does not exist, and nothing changes;
#        * the label is a project the reader may see, and a label the reader cannot
#          see is neither replaced nor taken off by them;
#        * mute and archive are the person's own and nobody else's;
#        * an answer draws the head into the opening that asked and no other.
# How:   requests of signed-in people, each refusal beside the same request of
#        somebody who gets through.
RSpec.describe 'The head of a conversation', :ci_guard, :conversations_on, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }
  let(:other_project) { in_org { create(:project, organisation: organisation, name: 'Intern-Okapi') } }
  let(:closed_project) { in_org { create(:project, organisation: organisation, name: 'Alt-Tapir', archived_at: 1.day.ago) } }

  # An account admin who starts the conversation.
  let(:ada) { person('Ada', 'Autorin', admin_role) }
  # A member of the labelled project, who takes part.
  let(:ben) { person('Ben', 'Leser', member_role, projects: [project]) }
  # A member of another project, who takes part: she cannot see the label.
  let(:cleo) { person('Cleo', 'Fremd', member_role, projects: [other_project]) }
  # An account admin who does not take part.
  let(:dora) { person('Dora', 'Admin', admin_role) }
  # Every right on the labelled project, and no part in the conversation.
  let(:finn) { person('Finn', 'Projekt', member_role, projects: [project]) }

  let(:token) { 'a1' * 16 }
  let!(:conversation) do
    Prosopite.pause do
      [ada, ben, cleo, dora, finn, closed_project]
      in_org do
        result = Actors::StartConversation.call(
          organisation: organisation, current_user: ada,
          params: { title: 'Budget-Giraffe', body: 'Das Angebot steht.', recipient_ids: [ben.id, cleo.id],
                    project_id: project.id }
        )
        result.success? ? result.resource : raise(result.errors.to_s)
      end
    end
  end

  before { Prosopite.pause } # the layout's render path repeats reads that are not this page's
  after do
    Prosopite.resume
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def in_org(&) = ActsAsTenant.with_tenant(organisation, &)

  def person(first_name, last_name, role, projects: [])
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      projects.each do |each_project|
        create(:project_permission, user: user, project: each_project, tickets_access: 'read_write',
                                    notes_access: 'read_write', documents_access: 'read_write')
      end
    end
    user
  end

  def write(author, body)
    in_org do
      result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                               current_user: author)
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  def current = in_org { Conversation.find(conversation.id) }
  def muted?(user) = in_org { Conversation.find(conversation.id).muted_by?(user) }
  def archived?(user) = in_org { Conversation.find(conversation.id).archived_by?(user) }
  def row_of(user) = in_org { Notification.find_by(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id) }
  def page = Nokogiri::HTML(response.body)
  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html' }
  def opening = "[data-conversation-id='#{conversation.id}'][data-conversation-view='#{token}']"
  def stream_targets = Nokogiri::HTML(response.body).css('turbo-stream').map { |stream| stream['targets'] }

  def change(attributes, headers: stream_headers)
    patch organisation_conversation_path(organisation, conversation),
          params: { conversation: attributes, conversation_view: token }, headers: headers
  end

  def act(action, headers: stream_headers)
    patch send(:"#{action}_organisation_conversation_path", organisation, conversation),
          params: { conversation_view: token }, headers: headers
  end

  def state
    in_org do
      found = Conversation.find(conversation.id)
      [found.title, found.project_id, NotificationSubscription.count,
       ConversationParticipant.where(conversation_id: conversation.id).where.not(archived_at: nil).count]
    end
  end

  def doors
    {
      'a new title' => -> { change({ title: 'Neu' }) },
      'a new label' => -> { change({ project_id: other_project.id }) },
      'archive' => -> { act(:archive) },
      'unarchive' => -> { act(:unarchive) },
      'mute' => -> { act(:mute) },
      'unmute' => -> { act(:unmute) }
    }
  end

  describe 'every door of the head' do
    it 'answers 404 to whoever does not take part, whatever right they hold, and changes nothing' do
      before_state = state
      [dora, finn].each do |outsider|
        doors.each do |door, request|
          sign_in outsider
          request.call
          expect(response).to have_http_status(:not_found), "#{door} answered #{response.status} for #{outsider.first_name}"
        end
      end
      expect(state).to eq(before_state)
    end

    it 'answers 404 at every door while conversations are switched off' do
      switch_conversations(on: false)
      before_state = state
      doors.each do |door, request|
        sign_in ben
        request.call
        expect(response).to have_http_status(:not_found), "#{door} answered #{response.status}"
      end
      expect(state).to eq(before_state)
    end

    # A deactivated member is sent to the organisation picker before any door
    # runs (ApplicationController#load_tenant_from_session reads only active
    # organisations); nothing is changed.
    it 'leads a participant who was deactivated to the organisation picker at every door, and changes nothing' do
      in_org { Membership.find_by(user: ben).update!(active: false) }
      before_state = state
      doors.each do |door, request|
        sign_in ben
        request.call
        expect(response).to redirect_to(select_organisation_path), "#{door} answered #{response.status}"
      end
      expect(state).to eq(before_state)
    end
  end

  describe 'the menu' do
    it 'offers the four rare actions to a participant, on the page and in the lane' do
      sign_in ben
      get organisation_conversation_path(organisation, conversation)
      menu = page.at_css('[data-conversation-menu]')
      expect(menu.text).to include('Titel ändern', 'Projekt zuordnen', 'Stummschalten', 'Archivieren')

      get organisation_conversation_path(organisation, conversation, frame: 'content')
      expect(page.at_css('[data-conversation-menu]').text).to include('Stummschalten', 'Archivieren')
    end

    it 'offers "Projekt zuordnen" only to a reader who may see the label there is' do
      sign_in cleo
      get organisation_conversation_path(organisation, conversation)
      expect(page.at_css('[data-conversation-menu]').text).not_to include('Projekt zuordnen')
      expect(page.at_css('[data-conversation-project]')).to be_nil
      expect(response.body).not_to include('Relaunch-Zebra')
    end
  end

  describe 'the title' do
    it 'renames the conversation and draws the head again in this opening only' do
      sign_in ben
      change({ title: '  Neuer Name  ' })

      expect(response).to have_http_status(:ok)
      expect(current.title).to eq('Neuer Name')
      expect(response.headers['X-Conversation-Changed']).to eq('1')
      expect(stream_targets).to include("#{opening} #conversation_title", "#{opening} #conversation_menu",
                                        "#{opening} #conversation_details")
      expect(response.body).to include('Neuer Name')
    end

    it 'takes the title off with an empty field: the conversation is named after the people again' do
      sign_in ben
      change({ title: '' })

      expect(current.title).to be_nil
      expect(response.body).to include('Ada Autorin')
    end

    it 'refuses a title that is too long and keeps the form open with the reason' do
      sign_in ben
      change({ title: 'x' * (Conversation::MAX_TITLE_LENGTH + 1) })

      expect(response).to have_http_status(:unprocessable_content)
      expect(current.title).to eq('Budget-Giraffe')
      form = Nokogiri::HTML(response.body).at_css('[data-conversation-head-form="title"]')
      expect(form['hidden']).to be_nil
      expect(form.at_css('[data-conversation-head-error]')).to be_present
    end

    # The database takes no NUL in a text, and the error it raised came back as a 500.
    it 'refuses a title with a NUL inside and keeps the form open with the reason' do
      sign_in ben
      change({ title: "Budget\u0000Neu" })

      expect(response).to have_http_status(:unprocessable_content)
      expect(current.title).to eq('Budget-Giraffe')
      expect(Nokogiri::HTML(response.body).at_css('[data-conversation-head-form="title"] [data-conversation-head-error]'))
        .to be_present
    end

    it 'asks the read rule again under the lock: a participation that ended meanwhile changes nothing' do
      sign_in ben
      allow_any_instance_of(Conversation).to receive(:lock!).and_wrap_original do |original, *args|
        ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all
        original.call(*args)
      end
      change({ title: 'Zu spät' })

      expect(response).to have_http_status(:not_found)
      expect(current.title).to eq('Budget-Giraffe')
    end

    it 'answers 400 to fields that are no form, and changes nothing' do
      before_state = state
      ['Neu', %w[Neu]].each do |fields|
        sign_in ben # the page of an error signs the session out
        patch organisation_conversation_path(organisation, conversation),
              params: { conversation: fields, conversation_view: token }, headers: stream_headers
        expect(response).to have_http_status(:bad_request), "#{fields.inspect} answered #{response.status}"
      end
      expect(state).to eq(before_state)
    end

    it 'leads a form sent without a script to the page of the conversation' do
      sign_in ben
      change({ title: 'Ohne Skript' }, headers: {})

      expect(response).to redirect_to(organisation_conversation_path(organisation, conversation))
      expect(current.title).to eq('Ohne Skript')
    end
  end

  describe 'the label' do
    it 'labels with a project the reader may see, and takes the label off' do
      in_org do
        create(:project_permission, user: ben, project: other_project, tickets_access: 'read_only', notes_access: 'no_access',
                                    documents_access: 'no_access')
      end
      sign_in ben
      change({ project_id: other_project.id })
      expect(current.project_id).to eq(other_project.id)
      expect(response.body).to include('Intern-Okapi')

      change({ project_id: '' })
      expect(current.project_id).to be_nil
    end

    it 'refuses a project the reader may not see, an archived one and one that names nothing, as one answer' do
      sign_in ben
      answers = [other_project.id, closed_project.id, SecureRandom.uuid, 'kein-projekt'].map do |id|
        change({ project_id: id })
        [response.status, Nokogiri::HTML(response.body).at_css('[data-conversation-head-error]')&.text&.strip]
      end

      expect(answers.uniq.size).to eq(1)
      expect(answers.first.first).to eq(422)
      expect(current.project_id).to eq(project.id)
    end

    it 'keeps an archived label its reader may see: the form shows it chosen, and sends it back unchanged' do
      in_org { Conversation.find(conversation.id).update_columns(project_id: closed_project.id) }
      sign_in ada
      get organisation_conversation_path(organisation, conversation)
      chosen = page.at_css('[data-conversation-head-form="project"] select option[selected]')
      expect(chosen&.[]('value')).to eq(closed_project.id)

      change({ project_id: closed_project.id })
      expect(response).to have_http_status(:ok)
      expect(current.project_id).to eq(closed_project.id)

      change({ project_id: project.id })
      expect(current.project_id).to eq(project.id)
    end

    # Ada may see every project, the archived one included: only the rule that
    # a label is an active project refuses it.
    it 'refuses an archived project to a reader who may see it, while it is not the label there is' do
      sign_in ada
      change({ project_id: closed_project.id })

      expect(response).to have_http_status(:unprocessable_content)
      expect(current.project_id).to eq(project.id)
    end

    it 'leaves a label the reader cannot see alone, and still takes their title' do
      sign_in cleo
      change({ project_id: '' })
      expect(response).to have_http_status(:unprocessable_content)
      expect(current.project_id).to eq(project.id)

      change({ project_id: other_project.id })
      expect(response).to have_http_status(:unprocessable_content)
      expect(current.project_id).to eq(project.id)

      change({ title: 'Von Cleo' })
      expect(response).to have_http_status(:ok)
      expect(current).to have_attributes(title: 'Von Cleo', project_id: project.id)
      expect(response.body).not_to include('Relaunch-Zebra')
    end

    # Ben had the form open; Ada labelled the conversation with a project Ben
    # cannot see. His form is not drawn again (the label is hidden from him),
    # and the reason still stands in the head.
    it 'says why a label was refused when the form it came from is drawn no more' do
      in_org { Conversation.find(conversation.id).update_columns(project_id: other_project.id) }
      sign_in ben
      change({ project_id: '' })

      expect(response).to have_http_status(:unprocessable_content)
      expect(current.project_id).to eq(other_project.id)
      expect(page.at_css('[data-conversation-head-form="project"]')).to be_nil
      expect(page.at_css('[data-conversation-head-error]')&.text&.strip)
        .to eq(I18n.t('services.actors.conversations.invalid_project', locale: :de))
    end
  end

  describe 'mute' do
    it 'mutes for the person alone: the head says so, and the next message brings them no row' do
      sign_in ben
      act(:mute)

      expect(response).to have_http_status(:ok)
      expect(muted?(ben)).to be(true)
      expect(muted?(cleo)).to be(false)
      expect(Nokogiri::HTML(response.body).at_css('[data-conversation-muted]')).to be_present
      expect(response.body).to include('Stummschaltung aufheben')

      row_of(ben)&.then { |row| in_org { row.destroy! } }
      write(ada, 'Noch eine Frage.')
      expect(row_of(ben)).to be_nil
      expect(row_of(cleo)).to be_present
    end

    it 'ends the mute again' do
      sign_in ben
      act(:mute)
      act(:unmute)

      expect(response).to have_http_status(:ok)
      expect(muted?(ben)).to be(false)
      expect(response.body).to include('Stummschalten')
    end
  end

  describe 'the archive' do
    def list_titles(**query)
      get organisation_conversations_path(organisation, **query)
      page.css('[data-conversation-row] .people-row__name').map { |name| name.text.strip }
    end

    it 'archives for the person alone: their list leaves it out, their archived view lists it' do
      sign_in ben
      act(:archive)

      expect(response).to have_http_status(:ok)
      expect(response.headers['X-Conversation-Changed']).to eq('1')
      expect(Nokogiri::HTML(response.body).at_css('[data-conversation-archived]')).to be_present
      expect(list_titles).to be_empty
      expect(list_titles(archived: '1')).to eq(['Budget-Giraffe'])

      sign_in cleo
      expect(list_titles).to eq(['Budget-Giraffe'])
      expect(list_titles(archived: '1')).to be_empty
    end

    it 'archives the inbox row with it, and the answer draws the numbers of the navigation again' do
      expect(row_of(ben)).to be_unread
      sign_in ben
      act(:archive)

      expect(row_of(ben).reload).to be_state_archived
      expect(row_of(cleo)).to be_unread
      expect(response.body).to include('nav_messages_count')
    end

    it 'takes it out of the archive again' do
      sign_in ben
      act(:archive)
      act(:unarchive)

      expect(response).to have_http_status(:ok)
      expect(archived?(ben)).to be(false)
      expect(list_titles).to eq(['Budget-Giraffe'])
    end

    it 'brings it back with the next message of somebody else' do
      sign_in ben
      act(:archive)
      write(ada, 'Zurück aus dem Archiv?')

      expect(archived?(ben)).to be(false)
      expect(row_of(ben).reload).to be_unread
    end

    it 'draws the marks and the archive item again when a live answer brings a message that takes it out' do
      sign_in ben
      act(:archive)
      position = current.last_post_position
      write(ada, 'Zurück aus dem Archiv?')

      get timeline_organisation_conversation_path(organisation, conversation, after: position, live: 1,
                                                                              conversation_view: token),
          headers: stream_headers

      expect(stream_targets).to include("#{opening} #conversation_marks", "#{opening} #conversation_own_actions")
      expect(page.at_css('[data-conversation-archived]')).to be_nil
      expect(response.body).to include('Archivieren')
      expect(response.body).not_to include('Aus dem Archiv holen')
    end

    it 'draws the marks again with the answer to the reader\'s own reply, which takes it out as well' do
      sign_in ben
      act(:archive)
      post organisation_conversation_posts_path(organisation, conversation),
           params: { post: { body: 'Doch noch etwas.' }, conversation_view: token }, headers: stream_headers

      expect(archived?(ben)).to be(false)
      expect(stream_targets).to include("#{opening} #conversation_marks", "#{opening} #conversation_own_actions")
      expect(page.at_css('[data-conversation-archived]')).to be_nil
    end

    # A click with a modifier key, a window too narrow for the lane and a page
    # without scripts follow the address of the row; it led to "Alle", which
    # showed the conversation open beside a list without it.
    it 'links a row of the archive into the archive, also the row a read draws again' do
      sign_in ben
      act(:archive)
      into_archive = organisation_conversations_path(organisation, archived: '1', conversation: conversation.id)

      get organisation_conversations_path(organisation, archived: '1')
      link = page.at_css("#conversation_row_#{conversation.id} a")
      expect([link['href'], link['data-list-row-url-value']]).to eq([into_archive, into_archive])

      scope = page.at_css('[data-controller~="conversation-list-live"]')['data-conversation-list-scope']
      newest = in_org { ConversationPost.where(conversation_id: conversation.id).in_order.last }
      patch read_organisation_conversation_path(organisation, conversation),
            params: { up_to: newest.id, list_scope: scope },
            headers: stream_headers.merge('Referer' => "http://www.example.com#{into_archive}")
      row = Nokogiri::HTML5.fragment(response.body).css('turbo-stream')
                           .find { |stream| stream['targets'].to_s.include?('conversation_row_') }
      expect(Nokogiri::HTML5.fragment(row.at_css('template').inner_html).at_css('a')['href']).to eq(into_archive)

      sign_in cleo
      get organisation_conversations_path(organisation)
      expect(page.at_css("#conversation_row_#{conversation.id} a")['href'])
        .to eq(organisation_conversations_path(organisation, conversation: conversation.id))
    end

    it 'keeps the tabs of the list, and the archived view in the address the open list asks' do
      sign_in ben
      get organisation_conversations_path(organisation, archived: '1')

      tabs = page.css('[data-conversation-list-tabs] [role="tab"]')
      expect(tabs.map { |tab| tab.text.strip }).to eq(%w[Alle Archiviert])
      expect(tabs.last['aria-selected']).to eq('true')
      expect(page.at_css('[data-controller~="conversation-list-live"]')['data-conversation-list-live-url-value'])
        .to include('archived=1')
    end
  end

  describe 'above the organisations' do
    let(:south) { create(:organisation, :conversations_enabled, name: 'Süd GmbH') }

    before do
      ActsAsTenant.with_tenant(south) do
        create(:membership, user: ben, organisation: south, role: create(:role, organisation: south), active: true)
      end
    end

    def all_titles(**query)
      get all_conversations_path(**query)
      expect(response).to have_http_status(:ok)
      page.css('[data-conversation-row] .people-row__name').map { |name| name.text.strip }
    end

    it 'leaves an archived conversation out of "Alle" and lists it under "Archiviert"' do
      sign_in ben
      expect(all_titles).to eq(['Budget-Giraffe'])

      act(:archive)

      expect(all_titles).to be_empty
      expect(all_titles(archived: '1')).to eq(['Budget-Giraffe'])
      expect(page.css('[data-conversation-list-tabs] [role="tab"]').map { |tab| tab.text.strip })
        .to eq(%w[Alle Archiviert])
      expect(page.at_css("#conversation_row_#{conversation.id} a")['href'])
        .to eq(all_conversations_path(archived: '1', conversation: conversation.id))
    end

    it 'keeps the archived view when an organisation is chosen in the select' do
      sign_in ben
      get all_conversations_path(archived: '1')
      form = page.at_css('form[data-all-conversations-tool="organisation"]')
      expect(form.at_css('input[type="hidden"][name="archived"]')&.[]('value')).to eq('1')

      get all_conversations_path
      expect(page.at_css('form[data-all-conversations-tool="organisation"] input[name="archived"]')).to be_nil
    end

    it 'keeps the archived view on the way to the list of the one organisation there is' do
      sign_in ada
      get all_conversations_path(archived: '1')

      expect(response).to redirect_to(organisation_conversations_path(organisation, archived: '1'))
    end
  end

  # A refusal that is no 404 and no 500 has no form at mute and archive: the
  # head says why all the same.
  describe 'a refusal of a writer' do
    it 'says why archive or mute was refused' do
      refusal = Actors::BaseActor::Result.new(success: false, errors: ['Das ging nicht.'], code: :validation_failed)
      allow(Actors::ArchiveConversation).to receive(:call).and_return(refusal)
      allow(Actors::MuteConversation).to receive(:call).and_return(refusal)
      %i[archive unarchive mute unmute].each do |action|
        sign_in ben
        act(action)
        expect(response).to have_http_status(:unprocessable_content), "#{action} answered #{response.status}"
        expect(page.at_css('[data-conversation-head-error]')&.text&.strip).to eq('Das ging nicht.'), action.to_s
      end
    end
  end

  # BaseActor answers an unexpected error with :internal_error in production
  # instead of raising it. That is our failure, not a sign that the reader
  # left: no 404, and the text of the error stays in the log.
  describe 'an unexpected failure of a writer' do
    let(:failure) do
      Actors::BaseActor::Result.new(success: false, errors: ['PG::ConnectionBad: geheim'], code: :internal_error)
    end

    it 'answers 500 to a new title or label, without its text' do
      allow(Actors::ChangeConversationHead).to receive(:call).and_return(failure)
      sign_in ben
      change({ title: 'Neu' })

      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).not_to include('geheim')
    end

    it 'answers 500 to archive and mute, without its text' do
      allow(Actors::ArchiveConversation).to receive(:call).and_return(failure)
      allow(Actors::MuteConversation).to receive(:call).and_return(failure)
      %i[archive unarchive mute unmute].each do |action|
        sign_in ben
        act(action)
        expect(response).to have_http_status(:internal_server_error), "#{action} answered #{response.status}"
        expect(response.body).not_to include('geheim')
      end
    end
  end
end
