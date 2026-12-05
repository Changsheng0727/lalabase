# frozen_string_literal: true

require 'rails_helper'

# What:  the addresses of an inbox that used to show a conversation: the address of a
#        notification row (open, show, as a mail carries it), and the lane addresses of
#        both inboxes (?notification=<row of a conversation>, ?conversation=<id>,
#        ?new=conversation). And the button "Nachricht" in the two inbox heads.
# Why:   where conversations are switched on in an organisation they have a place of
#        their own, the list of the conversations with a lane, and an inbox lists no row
#        about one. A bookmark, an open tab or a link in a mail still names the old way.
#        Each of them leads to the list of the conversations now, and the inbox heads no
#        longer offer to write a message.
# How:   one reader in an organisation that is on and in one that is off (the
#        organisation's own switch, the variable of the instance unset). A page is led
#        on; the frame of a lane never is, a redirected frame would draw the whole
#        target page into the lane. An id the reader does not read gets the answer of an
#        id that names nothing, compared with it, and no address that names it.
RSpec.describe 'The doors of an inbox to the conversations', :ci_guard, :real_transactions, type: :request do
  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Sued GmbH') }
  let(:reader) { create(:user, first_name: 'Lea', last_name: 'Leserin') }
  let(:author) { create(:user, first_name: 'Wilhelmine', last_name: 'Zeisig') }
  let(:lane_frame) { { 'Turbo-Frame' => 'ticket_pane' } }
  let(:every_state) { Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all') }
  let(:missing_title) { I18n.t('views.organisations.notifications.pane.missing_title') }
  let(:new_message_words) { I18n.t('views.organisations.conversations.shared.new_message') }

  before do
    switch_conversations(on: false)
    sign_in reader
    Prosopite.pause # the layout and the inbox repeat reads that are not this spec's
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  def join(org, person: reader)
    in_org(org) do
      create(:membership, user: person, organisation: org, role: create(:admin_role, organisation: org), active: true)
    end
  end

  # [row, conversation]: an unread row of the reader about a conversation they take part in.
  def own_conversation_in(org, title: 'Budget-Giraffe')
    conversation_notification_row(organisation: org, recipient: reader, author: author, title: title)
  end

  # [row, conversation] of a conversation the reader does not take part in.
  def others_conversation_in(org)
    third = create(:user)
    conversation_notification_row(organisation: org, recipient: third, author: author, title: 'Fremde Runde')
  end

  def leave!(org, conversation)
    in_org(org) { ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id).delete_all }
  end

  def state_of(row) = ActsAsTenant.without_tenant { Notification.find(row.id).state }
  def html(body = response.body) = Nokogiri::HTML5(body)
  def messages_of(org, **) = organisation_conversations_path(org, **)
  def inbox_of(org, **) = organisation_notifications_path(org, state_filters: every_state, **)
  def inbox_above(**) = all_inboxes_path(state_filters: every_state, **)

  def led_to(address)
    aggregate_failures do
      expect(response).to have_http_status(:see_other)
      expect(response.location).to eq("http://www.example.com#{address}")
    end
  end

  def missing_lane?(body = response.body)
    html(body).at_css('turbo-frame#ticket_pane .inbox-lane-notice__title')&.text == missing_title
  end

  # What a request answered, without the ids its own address named: the status, where it
  # leads, and the lane it drew. Two requests with the same answer tell nothing apart.
  def answer_of(address, named:, headers: {})
    get address, headers: headers
    lane = html.at_css('turbo-frame#ticket_pane')&.to_html.to_s
    [response.status, response.location, named.reduce(lane) { |markup, id| markup.gsub(id.to_s, 'NAMED') }]
  end

  describe 'the address of a row about a conversation' do
    before { join(on) && join(off) }

    it 'leads to the list of the conversations with the conversation in its lane, and reads nothing' do
      row, conversation = own_conversation_in(on)

      get open_organisation_notification_path(on, row)

      led_to(messages_of(on, conversation: conversation.id))
      expect(state_of(row)).to eq('queued')
    end

    it 'leads there from the show address of the row as well' do
      row, conversation = own_conversation_in(on)

      get organisation_notification_path(on, row)

      led_to(messages_of(on, conversation: conversation.id))
      expect(state_of(row)).to eq('queued')
    end

    # A phone says so in the address, and the list of the conversations leads a phone on to
    # the page of the conversation. Nothing else of the address travels.
    it 'keeps the viewport the address names, and nothing else of it' do
      row, conversation = own_conversation_in(on)

      get open_organisation_notification_path(on, row, source: 'email', viewport: 'mobile', search: 'Budget')
      led_to(messages_of(on, conversation: conversation.id, viewport: 'mobile'))

      get open_organisation_notification_path(on, row, viewport: 'wide"><script>')
      led_to(messages_of(on, conversation: conversation.id))
    end

    it 'follows a link in a mail to the list of the conversations, with the lane open on that conversation' do
      row, conversation = own_conversation_in(on)

      get open_organisation_notification_path(on, row, source: 'email')
      follow_redirect!

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(request.path).to eq(messages_of(on))
        expect(html.at_css('.conversations-page')['class'].split).to include('show-content')
        expect(html.at_css('turbo-frame#ticket_pane turbo-frame#ticket_display_frame')['src'])
          .to eq(organisation_conversation_path(on, conversation, frame: 'content', frame_id: 'ticket_display_frame'))
        expect(state_of(row)).to eq('queued')
      end
    end

    # Before: the start page of the organisation, the target of a row whose subject has no
    # page of its own.
    it 'leads where it led before in an organisation where conversations are off, and names no conversation' do
      row, conversation = own_conversation_in(off)

      get open_organisation_notification_path(off, row)

      aggregate_failures do
        expect(response).to have_http_status(:see_other)
        expect(response.location)
          .to eq("http://www.example.com#{organisation_root_path(organisation_id: off.id)}?from_notification=true")
        expect(response.location).not_to include(conversation.id)
        expect(state_of(row)).to eq('queued')
      end
    end

    # The show address is what a mail falls back to when the open address cannot be built.
    # For every row but the one of a conversation that has a place of its own it asks the
    # row for an address the row does not have, and raises. That is older than the doors and
    # not theirs to change: this example only holds that a door changes nothing where
    # conversations are off.
    it 'answers the show address as before in an organisation where conversations are off' do
      row, = own_conversation_in(off)

      expect { get organisation_notification_path(off, row) }.to raise_error(NoMethodError, /action_url/)
      expect(state_of(row)).to eq('queued')
    end

    it 'answers the row of somebody else as before, and names no conversation' do
      theirs, conversation = others_conversation_in(on)

      get open_organisation_notification_path(on, theirs)

      aggregate_failures do
        expect(response).to redirect_to(organisation_notifications_path(on))
        expect(flash[:alert]).to eq(I18n.t('flash.notifications.wrong_user_redirect'))
        expect(response.location).not_to include(conversation.id, 'conversation')
      end

      get organisation_notification_path(on, theirs)
      expect(response).to have_http_status(:not_found)
      expect(response.location).to be_nil
    end

    it 'answers the own row of a conversation the reader left as a row they may not open' do
      row, conversation = own_conversation_in(on)
      leave!(on, conversation)

      get open_organisation_notification_path(on, row)

      aggregate_failures do
        expect(response).to have_http_status(:found)
        expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
        expect(response.location).not_to include(conversation.id, 'conversation')
        expect(state_of(row)).to eq('queued')
      end

      get organisation_notification_path(on, row)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'an old lane address of the inbox of an organisation' do
    before { join(on) && join(off) }

    it 'leads a page that names a row about a conversation to the list of the conversations' do
      row, conversation = own_conversation_in(on)

      get inbox_of(on, notification: row.id)

      led_to(messages_of(on, conversation: conversation.id))
      expect(state_of(row)).to eq('queued')
    end

    it 'leads a page that names a conversation there, without the list state of the inbox' do
      _row, conversation = own_conversation_in(on)

      get inbox_of(on, conversation: conversation.id, search: 'Budget', view_mode: 'chronological', period: 'all')

      led_to(messages_of(on, conversation: conversation.id))
    end

    it 'leads a page that names the form there, with the form in the lane' do
      get inbox_of(on, new: 'conversation', search: 'Budget')
      led_to(messages_of(on, new: 'conversation'))

      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(html.at_css('turbo-frame#ticket_pane form#new_conversation_form')).to be_present
    end

    # A phone says so in its address, and the list of the conversations leads a phone on to
    # the page of the conversation or of the form. A door that swallowed the word would
    # show the phone the wide page first.
    it 'keeps the viewport a page names, and no other word of its address' do
      row, conversation = own_conversation_in(on)

      get inbox_of(on, notification: row.id, viewport: 'mobile', search: 'Budget')
      led_to(messages_of(on, conversation: conversation.id, viewport: 'mobile'))

      get inbox_of(on, conversation: conversation.id, viewport: 'mobile', period: 'all')
      led_to(messages_of(on, conversation: conversation.id, viewport: 'mobile'))

      get inbox_of(on, new: 'conversation', viewport: 'mobile')
      led_to(messages_of(on, new: 'conversation', viewport: 'mobile'))

      get inbox_of(on, new: 'conversation', viewport: 'wide"><script>')
      led_to(messages_of(on, new: 'conversation'))
    end

    it 'still opens the row about a ticket a page names' do
      project = in_org(on) { create(:project, organisation: on, name: 'Lager') }
      ticket_row = unread_ticket_rows(recipient: reader, project: project, count: 1).first

      get inbox_of(on, notification: ticket_row.id, new: 'conversation')

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(response.location).to be_nil
        expect(html.at_css('turbo-frame#ticket_pane .inbox-lane-content')).to be_present
        expect(missing_lane?).to be(false)
      end
    end

    it 'answers the frame of the lane with the missing lane for each of the three, and never leads it on' do
      row, conversation = own_conversation_in(on)

      aggregate_failures do
        [{ notification: row.id }, { conversation: conversation.id }, { new: 'conversation' }].each do |lane|
          get inbox_of(on, **lane), headers: lane_frame

          expect(response).to have_http_status(:ok), lane.inspect
          expect(response.location).to be_nil, lane.inspect
          expect(missing_lane?).to be(true), lane.inspect
          expect(response.body).not_to include(conversation.id, 'new_conversation_form', '<html')
        end
      end
    end

    it 'does not lead the answer of the search on, a load of the list frame' do
      _row, conversation = own_conversation_in(on)

      get inbox_of(on, conversation: conversation.id, search: 'Budget'), headers: { 'Turbo-Frame' => 'notifications_list_frame' }

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(response.location).to be_nil
        expect(html.at_css('turbo-frame#notifications_list_frame')).to be_present
      end
    end

    it 'answers a conversation the reader does not read like one that does not exist, on a page and in a frame' do
      _row, left = own_conversation_in(on, title: 'Verlassen')
      leave!(on, left)
      _theirs, others = others_conversation_in(on)
      _off_row, elsewhere = own_conversation_in(off, title: 'Woanders')
      named = [left, others, elsewhere].map(&:id) + ['no-uuid']

      [{}, lane_frame].each do |headers|
        unknown = SecureRandom.uuid
        nothing = answer_of(inbox_of(on, conversation: unknown), named: [unknown], headers: headers)
        expect(nothing.first(2)).to eq([200, nil])
        expect(nothing.last).to include(missing_title)

        named.each do |id|
          expect(answer_of(inbox_of(on, conversation: id), named: [id], headers: headers)).to eq(nothing), "#{id} #{headers}"
          expect(response.body).not_to include('/conversations?conversation=')
        end
      end
    end

    it 'answers a row the reader does not read like one that does not exist, on a page and in a frame' do
      left_row, left = own_conversation_in(on, title: 'Verlassen')
      leave!(on, left)
      theirs, = others_conversation_in(on)

      [{}, lane_frame].each do |headers|
        unknown = SecureRandom.uuid
        nothing = answer_of(inbox_of(on, notification: unknown), named: [unknown], headers: headers)
        expect(nothing.first(2)).to eq([200, nil])
        expect(nothing.last).to include(missing_title)

        [left_row.id, theirs.id, 'no-uuid'].each do |id|
          expect(answer_of(inbox_of(on, notification: id), named: [id], headers: headers)).to eq(nothing), "#{id} #{headers}"
        end
      end
    end

    it 'answers as before in an organisation where conversations are off, for each of the three' do
      row, conversation = own_conversation_in(off)

      aggregate_failures do
        get inbox_of(off, notification: row.id)
        expect(response).to have_http_status(:ok)
        expect(response.location).to be_nil
        expect(controller.instance_variable_get(:@pane_state)).to eq(:non_ticket)
        expect(response.body).not_to include(conversation.id)

        [{ conversation: conversation.id }, { new: 'conversation' }].each do |lane|
          get inbox_of(off, **lane)
          expect(response).to have_http_status(:ok), lane.inspect
          expect(response.location).to be_nil, lane.inspect
          expect(controller.instance_variable_get(:@pane_state)).to be_nil, lane.inspect
          expect(html.at_css('.inbox-page')['class'].split).not_to include('show-content')
        end
      end
    end
  end

  # A reader with several organisations asked above them and stays there: the door leads
  # to the list of the conversations above the organisations (GET /conversations), where
  # the session and the host do not move and the form has its "In". Since that page
  # exists; until then the door led into the organisation of the conversation.
  describe 'an old lane address of the inbox above the organisations' do
    before { join(on) && join(off) }

    def messages_above(**) = all_conversations_path(**)

    it 'leads a page that names a row about a conversation to the list of the conversations above the organisations, ' \
       'which opens it in its lane' do
      row, conversation = own_conversation_in(on)

      get inbox_above(notification: row.id)

      led_to(messages_above(conversation: conversation.id))
      expect(state_of(row)).to eq('queued')

      get response.location
      expect(response).to have_http_status(:ok)
      expect(html.at_css('turbo-frame#ticket_pane')['src']).to eq(messages_above(conversation: conversation.id))
      expect(state_of(row)).to eq('queued')
    end

    it 'leads a page that names a conversation there once the read rule found it, with no list state of the inbox' do
      _row, conversation = own_conversation_in(on)
      allow(Conversations::Locate).to receive(:call).and_call_original

      get inbox_above(conversation: conversation.id, search: 'Budget', org: on.id)

      led_to(messages_above(conversation: conversation.id))
      expect(Conversations::Locate).to have_received(:call).with(user: reader, id: conversation.id)
    end

    it 'leads the form there, where "In" names the one organisation the reader may write in' do
      expect(Conversations.organisations_for(reader).to_a).to eq([on])

      get inbox_above(new: 'conversation')
      led_to(messages_above(new: 'conversation'))

      get response.location, headers: lane_frame
      form = html.at_css('turbo-frame#ticket_pane #new_conversation_form')
      expect(form['action']).to eq(organisation_conversations_path(on))
      expect(form.at_css('[data-conversation-in]').text).to eq('Nord GmbH')
    end

    # Until the page above existed there was no place to choose "In", and the form of a
    # reader who may write in several was led back to the inbox without the parameter.
    it 'leads the form there as well while the reader may write in several, where "In" is a choice' do
      second = create(:organisation, :conversations_enabled, name: 'West GmbH')
      join(second)
      expect(Conversations.organisations_for(reader).to_a).to contain_exactly(on, second)

      get all_inboxes_path(state_filters: %w[unread], search: 'Budget', new: 'conversation')
      led_to(messages_above(new: 'conversation'))

      get response.location, headers: lane_frame
      offered = html.css('#new_conversation_form select#conversation_in option').map { |option| option['value'] }.compact_blank
      expect(offered).to contain_exactly(on.id, second.id)
    end

    it 'keeps the viewport a page names, and no other word of its address' do
      row, conversation = own_conversation_in(on)

      get inbox_above(notification: row.id, viewport: 'mobile', search: 'Budget')
      led_to(messages_above(conversation: conversation.id, viewport: 'mobile'))

      get inbox_above(conversation: conversation.id, viewport: 'mobile', org: on.id)
      led_to(messages_above(conversation: conversation.id, viewport: 'mobile'))

      get inbox_above(new: 'conversation', viewport: 'mobile')
      led_to(messages_above(new: 'conversation', viewport: 'mobile'))
    end

    # With one organisation there is no page above the organisations: its address leads
    # into the inbox of that organisation and keeps no word of what it named. So the door
    # answers first, and it leads into the list of that organisation's conversations.
    it 'leads a reader with one organisation into the list of that organisation, and into its inbox for the rest' do
      row, conversation = own_conversation_in(on)
      in_org(off) { Membership.find_by(user: reader, organisation: off).update!(active: false) }
      expect(reader.reload.active_organisations.to_a).to eq([on])

      get inbox_above(notification: row.id)
      led_to(messages_of(on, conversation: conversation.id))
      get inbox_above(conversation: conversation.id)
      led_to(messages_of(on, conversation: conversation.id))
      get inbox_above(new: 'conversation')
      led_to(messages_of(on, new: 'conversation'))

      get inbox_above
      expect(response).to redirect_to(organisation_notifications_path(on))
    end

    it 'leads a reader whose one organisation has conversations off into its inbox, as before' do
      row, conversation = own_conversation_in(off)
      in_org(on) { Membership.find_by(user: reader, organisation: on).update!(active: false) }
      expect(reader.reload.active_organisations.to_a).to eq([off])

      [{ notification: row.id }, { conversation: conversation.id }, { new: 'conversation' }].each do |lane|
        get inbox_above(**lane)

        expect(response).to redirect_to(organisation_notifications_path(off)), lane.inspect
        expect(response.location).not_to include(conversation.id)
      end
    end

    it 'answers the form as before for a reader with no organisation to write in' do
      on.update!(conversations_enabled: false)
      expect(Conversations.organisations_for(reader).to_a).to eq([])

      get inbox_above(new: 'conversation')

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(response.location).to be_nil
        expect(html.at_css('.inbox-page')['class'].split).not_to include('show-content')
        expect(response.body).not_to include('new_conversation_form')
      end
    end

    it 'answers the frame of the lane with the missing lane for each of the three, and never leads it on' do
      row, conversation = own_conversation_in(on)
      unknown = SecureRandom.uuid
      get inbox_above(notification: unknown), headers: lane_frame
      nothing = response.body
      expect(missing_lane?(nothing)).to be(true)

      aggregate_failures do
        [{ notification: row.id }, { conversation: conversation.id }, { new: 'conversation' }].each do |lane|
          get inbox_above(**lane), headers: lane_frame

          expect(response).to have_http_status(:ok), lane.inspect
          expect(response.location).to be_nil, lane.inspect
          expect(response.body).to eq(nothing), lane.inspect
        end
      end
    end

    it 'answers a conversation the reader does not read like one that does not exist, on a page and in a frame' do
      _row, left = own_conversation_in(on, title: 'Verlassen')
      leave!(on, left)
      _theirs, others = others_conversation_in(on)
      foreign = create(:organisation, :conversations_enabled, name: 'Fremd GmbH')
      _foreign_row, elsewhere = others_conversation_in(foreign)
      named = [left, others, elsewhere].map(&:id) + ['no-uuid']

      [{}, lane_frame].each do |headers|
        unknown = SecureRandom.uuid
        nothing = answer_of(inbox_above(conversation: unknown), named: [unknown], headers: headers)
        expect(nothing.first(2)).to eq([200, nil])
        expect(nothing.last).to be_present

        named.each do |id|
          expect(answer_of(inbox_above(conversation: id), named: [id], headers: headers)).to eq(nothing), "#{id} #{headers}"
          expect(response.body).not_to include('/conversations?conversation=')
        end
      end
    end

    it 'answers a row the reader does not read like one that does not exist, on a page and in a frame' do
      left_row, left = own_conversation_in(on, title: 'Verlassen')
      leave!(on, left)
      theirs, = others_conversation_in(on)

      [{}, lane_frame].each do |headers|
        unknown = SecureRandom.uuid
        nothing = answer_of(inbox_above(notification: unknown), named: [unknown], headers: headers)
        expect(nothing.first(2)).to eq([200, nil])
        expect(nothing.last).to be_present

        [left_row.id, theirs.id, 'no-uuid'].each do |id|
          expect(answer_of(inbox_above(notification: id), named: [id], headers: headers)).to eq(nothing), "#{id} #{headers}"
        end
      end
    end

    it 'answers as before what stands in the organisation where conversations are off' do
      row, conversation = own_conversation_in(off)

      aggregate_failures do
        [{ notification: row.id }, { conversation: conversation.id }].each do |lane|
          get inbox_above(**lane)
          expect(response).to have_http_status(:ok), lane.inspect
          expect(response.location).to be_nil, lane.inspect
          expect(html.at_css('turbo-frame#ticket_pane')['src']).to include(lane.values.first), lane.inspect
        end

        get inbox_above(notification: row.id), headers: lane_frame
        expect(response).to have_http_status(:ok)
        expect(missing_lane?).to be(true)
        get inbox_above(conversation: conversation.id), headers: lane_frame
        expect(response).to have_http_status(:ok)
        expect(missing_lane?).to be(true)
      end
    end
  end

  describe 'the button that wrote a message from an inbox head' do
    before { join(on) && join(off) }

    def expect_head_without_the_button(title)
      head = html.at_css('.people-head')

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(head.text).to include(title)
        expect(head.css('[title]').pluck('title')).not_to include(new_message_words)
        expect(html.at_css('[data-inbox-new-message], #inbox_new_message')).to be_nil
        expect(html.css('a[href*="new=conversation"]')).to be_empty
      end
    end

    it 'is gone from the head of the inbox of an organisation' do
      get inbox_of(on)

      expect_head_without_the_button(I18n.t('views.organisations.notifications.index.title'))
    end

    it 'is gone from the head of the inbox above the organisations' do
      get inbox_above

      expect_head_without_the_button(I18n.t('views.all_inboxes.title'))
    end

    it 'is not drawn again by the answer of the search either' do
      [inbox_of(on, search: 'Budget'), inbox_above(search: 'Budget')].each do |address|
        get address, headers: { 'Turbo-Frame' => 'notifications_list_frame' }

        expect(response).to have_http_status(:ok)
        expect(html.at_css('turbo-frame#notifications_list_frame turbo-stream[target="inbox_list_tools"]')).to be_present
        expect(response.body).not_to include('inbox_new_message', 'new=conversation')
      end
    end

    it 'leaves the list of the conversations its own' do
      get messages_of(on)

      expect(response).to have_http_status(:ok)
      link = html.at_css(%(.people-head a[title="#{new_message_words}"]))
      expect(link['href']).to eq(messages_of(on, new: 'conversation'))
    end
  end
end
