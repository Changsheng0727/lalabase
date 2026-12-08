# frozen_string_literal: true

require 'rails_helper'

# What:  an organisation as a guest sees it (the role an invitation into a conversation gives,
#        Role.guest_for: no seat, no right), and a guest as the others see one:
#        * the start of the organisation leads a guest to the list of the conversations, and
#          to the inbox where conversations are off, with what the address asks of the
#          assistant panel; a guest given the times and everybody else keep the overview;
#        * the sidebar and the phone's "Mehr" page offer a guest the inbox and the
#          conversations, and nothing of the projects, the times, the meetings, the people,
#          the search or the assistant; a project stays closed;
#        * a row of the list and the head of the conversation (in the lane and on its page)
#          name a participant whose role takes no seat with "(Gast)", in the list of one
#          organisation and in the list above them; a member whose role takes a seat is
#          named as before.
# Why:   the sidebar opened only for somebody who reads projects, times, people or the
#        assistant, so a guest saw no inbox and no conversation in it, and landed on an
#        overview with nothing to show.
# How:   requests of signed-in people; the markup read for links and names.
RSpec.describe 'The side of a guest', :ci_guard, type: :request do
  let(:organisation) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:seat_role) { in_org { create(:role, organisation: organisation) } }
  let(:guest_role) { in_org { Role.guest_for(organisation) } }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }

  let(:ada) { person('Ada', 'Autorin', admin_role) }
  let(:ben) { person('Ben', 'Leser', seat_role, projects: [project]) }
  let(:gus) { person('Gus', 'Gast', guest_role) }

  let!(:conversation) do
    Prosopite.pause do
      [ada, ben, gus]
      start(title: 'Angebot', recipients: [ben, gus], body: 'Hallo zusammen.')
    end
  end

  before { Prosopite.pause } # the layout's render path repeats reads that are not this page's
  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role, projects: [], org: organisation)
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org(org) do
      create(:membership, user: user, organisation: org, role: role, active: true)
      projects.each do |each_project|
        create(:project_permission, user: user, project: each_project, tickets_access: 'read_write')
      end
    end
    user
  end

  def start(title:, recipients:, body:, by: ada, org: organisation)
    in_org(org) do
      result = Actors::StartConversation.call(organisation: org, current_user: by,
                                              params: { title: title, body: body, recipient_ids: recipients.map(&:id) })
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  def write(author, body)
    in_org do
      result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                               current_user: author)
      result.success? ? result.resource : raise(result.errors.to_s)
    end
  end

  def doc = Capybara.string(response.body)
  def sidebar = doc.find('#sidebar')
  def guest_mark(name) = I18n.t('views.organisations.conversations.shared.guest_name', name: name)

  describe 'where a guest lands' do
    it 'leads a guest from the start of the organisation to the list of the conversations' do
      sign_in gus
      get organisation_root_path(organisation)

      expect(response).to redirect_to(organisation_conversations_path(organisation))
    end

    it 'leads a guest to the inbox where conversations are off' do
      in_org { organisation.update!(conversations_enabled: false) }
      sign_in gus
      get organisation_root_path(organisation)

      expect(response).to redirect_to(organisation_notifications_path(organisation))
    end

    it 'keeps the overview for a guest who was given the times, as the sidebar offers it' do
      in_org { create(:time_session_permission, user: gus, project: project) }
      sign_in gus
      get organisation_root_path(organisation)

      expect(response).to have_http_status(:ok)
      expect(sidebar).to have_text(I18n.t('navigation.org_dashboard'))
    end

    it 'keeps what the address asks of the assistant panel on the way' do
      sign_in gus
      get organisation_root_path(organisation, assistant_chat_id: 'abc', assistant: 'full',
                                               assistant_artefact: 'Angebot', other: 'x')

      expect(response).to redirect_to(
        organisation_conversations_path(organisation, assistant_chat_id: 'abc', assistant: 'full',
                                                      assistant_artefact: 'Angebot')
      )
    end

    it 'leaves the overview to everybody else, a member without any right included' do
      bare = person('Bea', 'Ohnerecht', in_org { create(:role, organisation: organisation, billable: false) })

      [ada, ben, bare].each do |user|
        sign_in user
        get organisation_root_path(organisation)
        expect(response).to have_http_status(:ok), "#{user.first_name}: #{response.status}"
      end
    end

    it 'signs a guest in to the list of the conversations' do
      post user_session_path, params: { user: { email: gus.email, password: gus.password } }
      follow_redirect! while response.redirect? && request.path != organisation_conversations_path(organisation)

      expect(request.path).to eq(organisation_conversations_path(organisation))
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'what the sidebar offers a guest' do
    it 'offers the inbox and the conversations, nothing of the projects, times, meetings, people or search' do
      sign_in gus
      get organisation_conversations_path(organisation)

      expect(sidebar).to have_css("a[href='#{organisation_notifications_path(organisation)}']")
      expect(sidebar).to have_css("a[href='#{organisation_conversations_path(organisation)}']")
      [organisation_time_sessions_path(organisation), organisation_meetings_path(organisation),
       organisation_people_path(organisation), organisation_project_path(organisation, project),
       new_organisation_project_path(organisation)].each do |path|
        expect(sidebar).to have_no_css("a[href='#{path}']"), path
      end
      # The switcher above links every organisation to its start; the overview row is not offered.
      expect(sidebar).to have_no_text(I18n.t('navigation.org_dashboard'))
      expect(sidebar).to have_no_css('#assistant-panel-trigger')
      expect(sidebar).to have_no_text(I18n.t('navigation.projects_label'))
      expect(response.body).not_to include('Relaunch-Zebra')
    end

    it 'offers the inbox alone where conversations are off' do
      in_org { organisation.update!(conversations_enabled: false) }
      sign_in gus
      get organisation_notifications_path(organisation)
      follow_redirect! while response.redirect? # the inbox names its default filters in the address

      expect(response).to have_http_status(:ok)
      expect(sidebar).to have_css("a[href='#{organisation_notifications_path(organisation)}']")
      expect(sidebar).to have_no_css("a[href='#{organisation_conversations_path(organisation)}']")
    end

    it 'keeps the projects of a member who reads them' do
      sign_in ben
      get organisation_conversations_path(organisation)

      expect(sidebar).to have_text(I18n.t('navigation.projects_label'))
      expect(sidebar).to have_css("a[href^='#{organisation_project_path(organisation, project)}']")
    end

    it 'offers the conversations on the phone\'s "Mehr" page, and no area of the projects' do
      sign_in gus
      get organisation_mobile_more_path(organisation)

      expect(response).to have_http_status(:ok)
      expect(doc).to have_css("a[href='#{organisation_conversations_path(organisation)}']")
      [organisation_meetings_path(organisation), organisation_people_path(organisation)].each do |path|
        expect(doc).to have_no_css("a[href='#{path}']"), path
      end
    end

    it 'keeps a project closed to a guest' do
      sign_in gus
      get organisation_project_path(organisation, project)
      follow_redirect! while response.redirect?

      expect(request.path).not_to start_with(organisation_project_path(organisation, project))
      expect(response.body).not_to include('Relaunch-Zebra')
    end
  end

  describe '"(Gast)" at a participant whose role takes no seat' do
    it 'names the guest so in the row, its last line and the head of the conversation, and nobody else' do
      write(gus, 'Passt so.')
      sign_in ben
      get organisation_conversations_path(organisation, conversation: conversation.id)

      row = doc.find("#conversation_row_#{conversation.id}")
      expect(row).to have_text("#{guest_mark('Gus Gast')}: Passt so.")
      expect(row.find('.people-row__sub', match: :first)).to have_text(guest_mark('Gus Gast'))
      expect(row).to have_no_text(guest_mark('Ada Autorin'))

      get organisation_conversation_path(organisation, conversation)
      expect(doc.find('#conversation_audience')).to have_text(guest_mark('Gus Gast'))
      expect(doc.find('#conversation_audience')).to have_no_text(guest_mark('Ada Autorin'))
    end

    it 'names the guest so where the conversation has no title' do
      untitled = start(title: '', recipients: [gus], body: 'Ohne Titel.')
      sign_in ada
      get organisation_conversations_path(organisation)

      expect(doc.find("#conversation_row_#{untitled.id} .people-row__name"))
        .to have_text(guest_mark('Gus Gast'))
    end

    it 'names so a member whose own role takes no seat, and not a member whose role does' do
      cara = person('Cara', 'Kundin', in_org { create(:role, organisation: organisation, billable: false) })
      with_cara = start(title: 'Kundin', recipients: [cara, ben], body: 'Hallo.')
      sign_in ada
      get organisation_conversation_path(organisation, with_cara)

      expect(doc.find('#conversation_audience')).to have_text(guest_mark('Cara Kundin'))
      expect(doc.find('#conversation_audience')).to have_no_text(guest_mark('Ben Leser'))
    end

    it 'goes by the role in the organisation of the conversation, also above the organisations' do
      south = create(:organisation, :conversations_enabled, name: 'Süd GmbH')
      in_org(south) do
        create(:membership, user: ada, organisation: south, role: create(:admin_role, organisation: south), active: true)
        create(:membership, user: gus, organisation: south, role: create(:role, organisation: south), active: true)
      end
      in_south = start(title: 'Im Süden', recipients: [gus], body: 'Hallo.', org: south)
      sign_in ada
      get all_conversations_path

      expect(doc.find("#conversation_row_#{conversation.id}")).to have_text(guest_mark('Gus Gast'))
      expect(doc.find("#conversation_row_#{in_south.id}")).to have_no_text(guest_mark('Gus Gast'))
      expect(doc.find("#conversation_row_#{in_south.id}")).to have_text('Gus Gast')
    end
  end
end
