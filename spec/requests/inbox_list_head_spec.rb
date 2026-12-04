# frozen_string_literal: true

require 'rails_helper'

# What: the head of the inbox list (user, 2026-11-10).
#       - The inbox opens on "Alle" (unread and read), not on "Ungelesen".
#       - The status views read "Alle, Ungelesen, Gelesen, Archiviert", in that
#         order; "Gelesen" is new.
#       - The search answers while typing: the form debounces (auto-submit) and
#         reloads only the list frame, so the field keeps its focus and every
#         letter typed meanwhile. What depends on the search and stands outside
#         the frame (the status links, the project form, the type chip: they
#         carry the search in their addresses) rides along as a <turbo-stream>
#         INSIDE the frame answer, the time list's FRAME_DEPENDENT_REGIONS idiom.
# Why:  nobody found out that the search wanted Enter; and a status link drawn
#       before the search would drop it on the next click.
RSpec.describe 'Inbox list head', type: :request do
  before { Prosopite.pause } # pre-existing N+1 in the render path
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:role) { create(:admin_role, organisation: organisation) }
  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
  end
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  def notification_for(title, state:)
    ticket = ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, title: title) }
    ActsAsTenant.with_tenant(organisation) do
      create(:notification,
             recipient: user, organisation: organisation, project: project, notifiable: ticket,
             event_type: 'ticket_commented', channel: 'in_app', state: state,
             read_at: %i[read archived].include?(state) ? 1.hour.ago : nil,
             archived_at: state == :archived ? 1.hour.ago : nil)
    end
  end

  let!(:unread_one) { notification_for('Rechnungslauf', state: :delivered) }
  let!(:read_one) { notification_for('Exportfehler', state: :read) }
  let!(:archived_one) { notification_for('Startseite', state: :archived) }

  before do
    sign_in user
    ActsAsTenant.current_tenant = organisation
  end

  after { ActsAsTenant.current_tenant = nil }

  def doc_for(**params)
    get organisation_notifications_path(organisation, **params)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def view_word(key)
    I18n.t("views.organisations.notifications.filter.views.#{key}")
  end

  it 'opens on "Alle": unread and read, not archived' do
    get organisation_notifications_path(organisation)

    expect(response).to redirect_to(organisation_notifications_path(organisation, state_filters: %w[read unread]))
    follow_redirect!
    ids = controller.instance_variable_get(:@notifications).map(&:id)
    expect(ids).to contain_exactly(unread_one.id, read_one.id)
  end

  # The list partials are shared with the inbox above the organisations
  # (AllInboxesController): inside an organisation every address of the list
  # stays in that organisation.
  it 'searches and loads its next pages inside the organisation' do
    doc = doc_for(state_filters: %w[read unread])

    expect(doc.at_css('form.inbox-search')['action']).to eq(organisation_notifications_path(organisation))
    expect(doc.at_css('[data-controller~="neo-endless-scroll"]')['data-neo-endless-scroll-url-value'])
      .to eq(organisation_notifications_path(organisation))
  end

  it 'lists in-app rows only, never the mail twin of a notification' do
    mailed = ActsAsTenant.with_tenant(organisation) do
      create(:notification, recipient: user, organisation: organisation, project: project,
                            notifiable: unread_one.notifiable, event_type: 'ticket_commented',
                            channel: 'email', state: :delivered)
    end

    ids = doc_for(state_filters: %w[read unread], view_mode: 'chronological').css('.inbox-row').pluck('data-notification-id')
    expect(ids).to include(unread_one.id)
    expect(ids).not_to include(mailed.id)
  end

  it 'names the status views Alle, Ungelesen, Gelesen, Archiviert, in that order' do
    tabs = doc_for(state_filters: %w[read unread]).css('[role="tablist"] a[role="tab"]')

    expect(tabs.map { |tab| tab.children.find(&:text?)&.text.to_s.squish })
      .to eq(%w[all unread read archived].map { |key| view_word(key) })
    expect(tabs.first['aria-selected']).to eq('true')
  end

  # The bar of the ticket list (user, 2026-11-10): the views as its tabs (F10,
  # the same classes), the tools at the right end, the search the last of
  # them, a magnifier that grows into the field (F35, the same markers and
  # stylesheet).
  describe 'the bar of the ticket list' do
    it 'draws the views as the ticket list draws its tabs' do
      tabs = doc_for(state_filters: %w[read]).css('[role="tablist"] a[role="tab"]')
      active, *others = tabs.partition { |tab| tab['aria-selected'] == 'true' }.flatten(1).then { |a| [a.first, *a.drop(1)] }

      expect(active['class']).to eq("#{NeoFilterBarComponent::TAB_BASE_CLASSES} #{NeoFilterBarComponent::TAB_ACTIVE_CLASSES}")
      expect(others.map { |tab| tab['class'] })
        .to all(eq("#{NeoFilterBarComponent::TAB_BASE_CLASSES} #{NeoFilterBarComponent::TAB_INACTIVE_CLASSES}"))
      expect(active.text).to include(view_word(:read))
    end

    it 'puts the search last in the row, closed while it is empty' do
      row = doc_for(state_filters: %w[read unread]).at_css('.inbox-tools')
      search = row.at_css('[data-fb-search]')

      expect(search).to be_present
      expect(search['data-controller']).to eq('search-disclosure')
      expect(search.key?('data-fb-search-open')).to be(false)
      expect(search.at_css('button[data-fb-search-open-button]')).to be_present
      last_tool = row.css('[data-inbox-tool]').last
      expect(last_tool['data-inbox-tool']).to eq('search')
    end

    it 'stands open while a search is typed' do
      search = doc_for(state_filters: %w[read unread], search: 'Export').at_css('[data-fb-search]')

      expect(search.key?('data-fb-search-open')).to be(true)
      expect(search.at_css('input[name="search"]')['value']).to eq('Export')
    end
  end

  # One view switch on every page (user, 2026-11-11): the tickets' icon pair
  # (NeoViewSwitchComponent), in the page head, before "···" and "?". It used
  # to stand in the tools row as a frame of its own, active in the selected
  # tone.
  # Without ids the two routes of the bar act on the WHOLE inbox. The bar marks
  # its requests (selection=1), so one that leaves without ids is refused
  # (inbox_bulk_actions_spec) instead of reading or archiving everything.
  describe 'the bulk bar' do
    it 'marks both of its forms as requests of a selection, on the routes of this organisation' do
      forms = doc_for(state_filters: %w[unread read]).css('.inbox-bulk form[data-inbox-bulk-select-target="form"]')

      expect(forms.pluck('action')).to eq(
        [mark_all_read_organisation_notifications_path(organisation), archive_all_organisation_notifications_path(organisation)]
      )
      forms.each do |form|
        expect(form.at_css('input[type="hidden"][name="selection"]')['value']).to eq('1')
        expect(form['data-action']).to include('submit->inbox-bulk-select#guardSubmit')
        expect(form['data-inbox-bulk-select-confirm-param']).to be_nil
      end
    end
  end

  describe 'the view switch' do
    def switch_label = I18n.t('views.organisations.notifications.filter.view_label')

    def view_title(mode) = I18n.t("views.organisations.notifications.filter.view_#{mode}")

    it 'stands in the page head before "···", and no longer in the tools row' do
      doc = doc_for(state_filters: %w[read unread])
      head = doc.at_css('.people-head')
      switch = head.at_css("nav[aria-label='#{switch_label}']")

      expect(switch).to be_present
      expect(doc.at_css(".inbox-tools nav[aria-label='#{switch_label}'], .inbox-tools [data-inbox-tool='view-mode']")).to be_nil
      expect(doc.at_css('.inbox-view-mode')).to be_nil
      following = head.xpath('.//*').drop_while { |node| node != switch }
      expect(following).to include(head.at_css('details.more-menu'))
    end

    it 'is the one view switch: the list first, the bundles second, the active one marked' do
      tiles = doc_for(state_filters: %w[read unread], view_mode: 'chronological')
              .css("nav[aria-label='#{switch_label}'] a")

      expect(tiles.map { |tile| tile['title'] }).to eq([view_title(:chronological), view_title(:grouped)])
      expect(tiles.map { |tile| tile['aria-current'] }).to eq(['page', nil])
      expect(tiles.map { |tile| tile['class'] }).to all(include(*NeoViewSwitchComponent::TILE_CLASSES.split))
      expect(tiles.first['class']).to include(*NeoViewSwitchComponent::ACTIVE_CLASSES.split)
      expect(tiles.map { |tile| tile.at_css('svg') }).to all(be_present)
    end

    it 'marks the bundles by default' do
      tiles = doc_for(state_filters: %w[read unread]).css("nav[aria-label='#{switch_label}'] a")

      expect(tiles.map { |tile| tile['aria-current'] }).to eq([nil, 'page'])
    end

    it 'keeps the search in its links, and the frame answer draws it again with the search' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread], search: 'Export'),
          headers: { 'Turbo-Frame' => 'notifications_list_frame' }

      frame = Nokogiri::HTML(response.body).at_css('turbo-frame#notifications_list_frame')
      stream = frame.at_css('turbo-stream[action="replace"][target="inbox_view_switch"]')
      expect(stream).to be_present, 'the switch rides inside the frame, or Turbo drops it'
      drawn = Nokogiri::HTML(stream.at_css('template').inner_html)
      expect(drawn.at_css('#inbox_view_switch')).to be_present
      links = drawn.css("nav[aria-label='#{switch_label}'] a").map { |a| CGI.unescapeHTML(a['href']) }
      expect(links.size).to eq(2)
      expect(links).to all(include('search=Export'))
      expect(links.map { |href| Rack::Utils.parse_nested_query(URI(href).query)['view_mode'] })
        .to eq(%w[chronological grouped])
    end

    it 'sends no switch stream on a full page' do
      doc = doc_for(state_filters: %w[read unread])

      expect(doc.at_css('turbo-stream[target="inbox_view_switch"]')).to be_nil
      expect(doc.css('#inbox_view_switch').size).to eq(1)
    end
  end

  it 'shows only the read ones under "Gelesen", and marks it' do
    doc = doc_for(state_filters: %w[read])

    ids = controller.instance_variable_get(:@notifications).map(&:id)
    expect(ids).to eq([read_one.id])
    active = doc.at_css('[role="tablist"] a[aria-selected="true"]')
    expect(active.text).to include(view_word(:read))
  end

  it 'says so when nothing is read yet' do
    read_one.update!(state: :archived, archived_at: Time.current)
    doc = doc_for(state_filters: %w[read])

    expect(doc.text).to include(I18n.t('views.organisations.notifications.master_list.empty.nothing_read.title'))
  end

  describe 'the search' do
    it 'submits while typing, into the list frame, replacing the address' do
      form = doc_for(state_filters: %w[read unread]).at_css('form.inbox-search')

      expect(form['data-controller']).to eq('auto-submit')
      expect(form['data-turbo-frame']).to eq('notifications_list_frame')
      expect(form['data-turbo-action']).to eq('replace')
    end

    it 'keeps the open notification in the address' do
      form = doc_for(state_filters: %w[read unread], notification: read_one.id).at_css('form.inbox-search')

      expect(form.at_css('input[type="hidden"][name="notification"]')['value']).to eq(read_one.id)
    end

    it 'filters the list frame and redraws the status links with the search' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread], search: 'Export'),
          headers: { 'Turbo-Frame' => 'notifications_list_frame' }

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      frame = doc.at_css('turbo-frame#notifications_list_frame')
      expect(frame.text).to include('Exportfehler')
      expect(frame.text).not_to include('Rechnungslauf')

      stream = frame.at_css('turbo-stream[action="replace"][target="inbox_list_tools"]')
      expect(stream).to be_present, 'the tools ride inside the frame, or Turbo drops them'
      links = Nokogiri::HTML(stream.at_css('template').inner_html).css('a[role="tab"]').map { |a| a['href'] }
      expect(links.size).to eq(4)
      expect(links).to all(include('search=Export'))
    end

    it 'shows the whole view again once the field is empty' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread], search: ''),
          headers: { 'Turbo-Frame' => 'notifications_list_frame' }

      frame = Nokogiri::HTML(response.body).at_css('turbo-frame#notifications_list_frame')
      expect(frame.text).to include('Exportfehler', 'Rechnungslauf')
    end

    it 'sends no tools stream on a full page' do
      doc = doc_for(state_filters: %w[read unread])

      expect(doc.at_css('turbo-stream[target="inbox_list_tools"]')).to be_nil
      expect(doc.at_css('#inbox_list_tools')).to be_present
    end
  end

  # "+ Nachricht" (while conversations are switched on): outermost in the head of both
  # inboxes, the form in the lane on a wide screen and the form's own page without a lane.
  # Above the organisations the page exists only for the organisation the list names (or
  # the only one), so without one the button is for the lane only, and a person with no
  # organisation to write in gets none.
  describe '"+ Nachricht"' do
    def new_message(doc)
      doc.at_css('.people-head a[data-inbox-new-message]')
    end

    it 'stands outermost in the head, opens the form in the lane and names the page for a phone', :conversations_on do
      doc = doc_for(state_filters: %w[read unread])
      link = new_message(doc)

      expect(link).to be_present
      # The main action, but no square "+" (user, 2026-12-04): that "+" makes a thing of
      # the page's own kind, and here one writes a message, not a notification. So the
      # button names it, with the word and the bubble of a conversation row of this list.
      expect(link.text.strip).to eq(I18n.t('views.organisations.notifications.index.new_message'))
      expect(link['class'].to_s.split).to include('shadow-press')
      expect(link['class'].to_s.split).not_to include('w-8')
      expect(link.at_css("i.bi.#{Inbox::RowKind::ICONS.fetch(Notification::CONVERSATION_TYPE)}")).to be_present
      expect(link.at_css('svg')).to be_nil
      expect(link['title']).to eq(I18n.t('views.organisations.notifications.index.new_message_title'))
      # Review round 5 (finding 12): its name says what it does, also for a screen reader,
      # and holds the word it shows.
      expect(link['aria-label']).to eq(I18n.t('views.organisations.notifications.index.new_message_title'))
      address = URI(link['href'])
      expect(address.path).to eq(organisation_notifications_path(organisation))
      expect(Rack::Utils.parse_nested_query(address.query)).to include('new' => 'conversation', 'state_filters' => %w[read unread])
      expect(link['data-turbo-frame']).to eq('ticket_pane')
      expect(link['data-inbox-master-item-fullview-url-value']).to eq(new_organisation_conversation_path(organisation))
      expect(link['class'].to_s.split).not_to include('hidden')
      head = doc.at_css('.people-head').to_html
      expect(head.index('data-inbox-new-message')).to be > head.index('more-menu__trigger')
    end

    # Review of PR 308 (finding 9): the search reloads the list frame alone. The button and the
    # list state of a form open in the lane come along in its answer with the search: drawn at
    # page load they led back to the list without it.
    it 'comes along in the answer of the search with the search, and so does the list state of an open form', :conversations_on do
      get organisation_notifications_path(organisation, state_filters: %w[read unread], search: 'Budget', new: 'conversation'),
          headers: { 'Turbo-Frame' => 'notifications_list_frame' }

      frame = Nokogiri::HTML(response.body).at_css('turbo-frame#notifications_list_frame')
      button = frame.at_css('turbo-stream[action="replace"][target="inbox_new_message"] template a[data-inbox-new-message]')
      expect(Rack::Utils.parse_nested_query(URI(button['href']).query))
        .to include('new' => 'conversation', 'search' => 'Budget', 'state_filters' => %w[read unread])
      fields = frame.at_css('turbo-stream[action="replace"][target="conversation_compose_list"] template #conversation_compose_list')
      expect(fields.at_css('input[name="list[search]"]')['value']).to eq('Budget')
      expect(fields.css('input[name="list[state_filters][]"]').map { |field| field['value'] }).to eq(%w[read unread])

      get organisation_notifications_path(organisation, state_filters: %w[read unread], search: 'Budget')
      expect(response.body).not_to include('target="inbox_new_message"')
    end

    it 'is not drawn for a person the policy does not let start one', :conversations_on do
      expect(new_message(doc_for(state_filters: %w[read unread]))).to be_present

      allow_any_instance_of(ConversationPolicy).to receive(:create?).and_return(false)
      expect(new_message(doc_for(state_filters: %w[read unread]))).to be_nil
    end

    it 'stands in the head of an organisation that is switched on, not of one that is off, the variable unset' do
      switch_conversations(on: false)
      other = create(:organisation, name: 'Süd GmbH')
      ActsAsTenant.with_tenant(other) do
        create(:membership, user: user, organisation: other, role: create(:admin_role, organisation: other), active: true)
      end
      organisation.update!(conversations_enabled: true)

      expect(new_message(doc_for(state_filters: %w[read unread]))).to be_present

      get organisation_notifications_path(other, state_filters: %w[read unread])
      expect(response).to have_http_status(:ok)
      expect(new_message(Nokogiri::HTML(response.body))).to be_nil
      expect(response.body).not_to include('new=conversation')
    end

    it 'is not drawn while conversations are switched off' do
      switch_conversations(on: true)
      expect(new_message(doc_for(state_filters: %w[read unread]))).to be_present

      switch_conversations(on: false)
      expect(new_message(doc_for(state_filters: %w[read unread]))).to be_nil
    end

    describe 'above the organisations', :conversations_on, :real_transactions do
      let(:second) { create(:organisation, name: 'Zweite GmbH') }

      before do
        ActsAsTenant.with_tenant(second) { create(:membership, user: user, organisation: second, active: true) }
        ActsAsTenant.current_tenant = nil
      end

      def above(**params)
        get all_inboxes_path(**params)
        expect(response).to have_http_status(:ok)
        new_message(Nokogiri::HTML(response.body))
      end

      it 'opens the form in the lane of this page, and is for the lane only while the list names no organisation' do
        link = above(state_filters: %w[read unread])

        expect(URI(link['href']).path).to eq(all_inboxes_path)
        expect(Rack::Utils.parse_nested_query(URI(link['href']).query)).to include('new' => 'conversation')
        expect(link['class'].to_s.split).to include('hidden', 'lg:inline-flex')
        expect(link['data-inbox-master-item-fullview-url-value']).to be_nil
      end

      it 'names the page of the organisation the list is narrowed to' do
        link = above(org: second.id)

        expect(link['data-inbox-master-item-fullview-url-value']).to eq(new_organisation_conversation_path(second))
        expect(Rack::Utils.parse_nested_query(URI(link['href']).query)).to include('new' => 'conversation', 'org' => second.id)
        expect(link['class'].to_s.split).not_to include('hidden')
      end

      it 'comes along in the answer of the search with the search' do
        get all_inboxes_path(state_filters: %w[read unread], search: 'Budget'), headers: { 'Turbo-Frame' => 'notifications_list_frame' }

        frame = Nokogiri::HTML(response.body).at_css('turbo-frame#notifications_list_frame')
        button = frame.at_css('turbo-stream[action="replace"][target="inbox_new_message"] template a[data-inbox-new-message]')
        expect(URI(button['href']).path).to eq(all_inboxes_path)
        expect(Rack::Utils.parse_nested_query(URI(button['href']).query)).to include('new' => 'conversation', 'search' => 'Budget')
        expect(frame.at_css('turbo-stream[target="conversation_compose_list"] template input[name="list[search]"]')['value']).to eq('Budget')
      end

      it 'is not drawn for a person without an organisation to write in' do
        expect(above).to be_present

        allow(Conversations).to receive(:organisations_for).and_return(Organisation.none)
        expect(above).to be_nil
      end
    end
  end
end
