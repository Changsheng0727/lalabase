# frozen_string_literal: true

# What the pages of the conversations say about a conversation.
module ConversationsHelper
  # How long the newest post has to stand on screen before the page says it
  # showed it (the conversation-read controller, PATCH read with up_to).
  READ_AFTER_MS = 5000

  # The lane beside the list of the conversations. Its frame is the one the lane
  # partials of the inbox draw into and the draft guard watches (lane-draft-guard),
  # so the list shares both instead of copying them.
  LIST_LANE_FRAME_ID = 'ticket_pane'
  # The parameter of the list's address that names the conversation open in the lane.
  LIST_LANE_PARAM = 'conversation'
  # The token by which a page names the list it draws (#conversation_list_scope), as a
  # read says it back (Organisations::ConversationsController#read).
  LIST_SCOPE_FORMAT = /\A[0-9a-f]{32}\z/

  def conversation_read_after_ms
    READ_AFTER_MS
  end

  # The question before a member is removed (organisations/memberships, in the row and
  # in the panel). Where conversations are on in the organisation (`handover`, asked once
  # by the page) it asks to hand them over first, with the name the question uses: for
  # every member alike and without a number, so it tells nobody whether the member takes
  # part in a conversation. `name` is the member's full name, which the template hands in:
  # the question names the member in full before a destructive click, as the confirm
  # dialogs of the subscriber list do, and the name display register
  # (spec/views/name_display_register_guard_spec.rb) reads templates, not helpers. A
  # visible line goes through viewer_display_name.
  def member_remove_question(name:, handover:)
    [t('member_management.confirm_remove', name: name),
     (t('member_management.handover_first', name: name) if handover)].compact.join(' ')
  end

  # Whether the list this answer belongs to is the one above the organisations
  # (GET /conversations, AllConversationsController) and not the list of one
  # organisation. The page says so itself; an answer drawn into it by a controller of an
  # organisation (the row after a read, a refused form in its lane) says so through the
  # page it was asked from (ApplicationController#page_above_organisations?). Not "no
  # organisation is set": the lane above renders inside the organisation of its
  # conversation.
  def conversation_list_above?
    page_above_organisations?
  end

  # The address of the list a page of the conversations shows: the one owner of "which
  # list", so a row, the "+", the lane and the refetch all lead back to the page they
  # stand on.
  def conversation_list_path(**query)
    return all_conversations_path(**query) if conversation_list_above?

    organisation_conversations_path(current_organisation, **query)
  end

  # The parameter of the list's address that shows the person's archive ("Archiviert")
  # instead of everything else ("Alle"), and its one value.
  ARCHIVED_PARAM = 'archived'
  ARCHIVED_VALUE = '1'

  # The parameter of the list's address that shows the person's handover list: the
  # conversations in which at most one other person would stay without them
  # (Conversation.short_without). It wins over the archive where the address names both.
  HANDOVER_PARAM = 'handover'
  HANDOVER_VALUE = '1'
  HANDOVER_QUERY = { HANDOVER_PARAM => HANDOVER_VALUE }.freeze
  # The parameter that asks a conversation to draw its participants panel with the page
  # (a row of the handover list leads there), and its one value.
  PEOPLE_PARAM = 'people'
  PEOPLE_VALUE = '1'

  # Whether the address names the handover list. Asked by the controller of the list of
  # one organisation; the list above the organisations has no such mode.
  def self.handover_list?(request)
    request.query_parameters[HANDOVER_PARAM] == HANDOVER_VALUE
  end

  # Whether this page draws the person's handover list: the list of one organisation only.
  def conversation_list_handover?
    !conversation_list_above? && ConversationsHelper.handover_list?(request)
  end

  # Whether the list this request draws is the person's archive. Read from the
  # address the page or the open list asked (the live refetch asks the page's own).
  # Also asked by the controllers of both lists, with their request.
  def self.archived_list?(request)
    request.query_parameters[ARCHIVED_PARAM] == ARCHIVED_VALUE
  end

  def conversation_list_archived?
    ConversationsHelper.archived_list?(request) && !conversation_list_handover?
  end

  # The address of the list with a conversation open in its lane: what a row links to
  # and what the lane's frame asks for. A row of the archive leads into the archive: a
  # click with a modifier key, a window too narrow for the lane and a page without
  # scripts follow this address, and until 2026-12-08 it led to "Alle", which showed the
  # conversation open beside a list without it.
  # A row of the handover list keeps that mode in its address in the same way.
  def conversation_in_list_path(conversation)
    mode = if conversation_rows_handover? then HANDOVER_QUERY
           elsif conversation_rows_archived? then { ARCHIVED_PARAM => ARCHIVED_VALUE }
           else {}
           end
    conversation_list_path(**mode.symbolize_keys, LIST_LANE_PARAM.to_sym => conversation.id)
  end

  # Whether the rows drawn now stand in the archive. A page and its refetch draw their
  # own list (#conversation_list_archived?); the row a read draws again
  # (Organisations::ConversationsController#read) goes into the page that read was
  # asked from, read from its address as #conversation_list_above? reads which list it is.
  def conversation_rows_archived?
    return conversation_list_archived? unless action_name == 'read'

    !conversation_rows_handover? && conversation_read_source_query[ARCHIVED_PARAM] == ARCHIVED_VALUE
  end

  # Whether the rows drawn now stand in the handover list, asked as the archive is.
  def conversation_rows_handover?
    return conversation_list_handover? unless action_name == 'read'

    !conversation_list_above? && conversation_read_source_query[HANDOVER_PARAM] == HANDOVER_VALUE
  end

  # The query of the page a read was asked from, on this host; empty for any other.
  def conversation_read_source_query
    @conversation_read_source_query ||= begin
      source = URI.parse(request.referer.to_s)
      same_page = source.host == request.host && source.port == request.port
      same_page ? Rack::Utils.parse_query(source.query.to_s) : {}
    rescue URI::InvalidURIError
      {}
    end
  end

  # Where a row leads on a phone: the page of the conversation, in the handover list
  # with its participants panel asked for.
  def conversation_phone_path(conversation, organisation)
    panel = conversation_rows_handover? ? { PEOPLE_PARAM.to_sym => PEOPLE_VALUE } : {}
    organisation_conversation_path(organisation, conversation, viewport: 'mobile', **panel)
  end

  # The address of the list with the form that starts a conversation in its lane. Above
  # the organisations it keeps the organisation the list is narrowed to: the form reads
  # there where to write ("In"), and without it the writer would choose a second time.
  def conversation_compose_in_list_path
    conversation_list_path(**conversation_list_narrowing, new: InboxLane::NEW_CONVERSATION)
  end

  # The organisation the list above the organisations is narrowed to, as a parameter of
  # its address: an id or nothing. The page is drawn only for an id that names an
  # organisation of the list (AllConversationsController).
  def conversation_list_narrowing
    return {} unless conversation_list_above?

    named = request.query_parameters['org']
    chosen = Lalabase::Uuid.dashed(named) if named.is_a?(String)
    chosen ? { org: chosen } : {}
  end

  # The token of the list this page draws: another one for every page, written on the
  # mount of the list (#conversation_list_live_data) and said back by the read a
  # conversation in the lane books (conversation-read, `list_scope`). The answer of that
  # read draws the row of its conversation into the list with this token and into no
  # other (#conversation_list_row_target). Both lists draw a row with one id, and an
  # answer arrives when it arrives: until 2026-12-05 one that came after the reader had
  # gone on to the other list drew its row there, with the link and without the
  # organisation of the list it was asked from. Presentation identity only, like
  # #conversation_view_token: who reads is asked of the rule again.
  def conversation_list_scope
    @conversation_list_scope ||= SecureRandom.hex(16)
  end

  # Where the answer of a read draws the row of `conversation`: inside the list a page
  # named by `scope`, a token in LIST_SCOPE_FORMAT.
  def conversation_list_row_target(conversation, scope)
    "[data-conversation-list-scope='#{scope}'] #conversation_row_#{conversation.id}"
  end

  # The data of the page wrapper. On a desk: the lane (layout-toggle, index-page, as on
  # the other pages of a list with a lane), the question before typed text is lost in it
  # (lane-draft-guard) and the switch to the phone's page. A phone has no lane: its page
  # carries the switch alone.
  def conversations_page_data(viewport_mode:)
    viewport = { viewport_breakpoint_value: MeetingsHelper::LANE_FULL_PAGE_BELOW_PX,
                 viewport_current_mode_value: viewport_mode }
    return viewport.merge(controller: 'viewport') if viewport_mode == 'mobile'

    viewport.merge(
      controller: 'layout-toggle index-page lane-draft-guard viewport',
      lane_draft_guard_question_value: t('views.organisations.notifications.pane.discard_draft'),
      layout_toggle_detail_frame_id_value: LIST_LANE_FRAME_ID,
      layout_toggle_content_selector_value: '.inbox-lane-content',
      layout_toggle_selected_row_selector_value: '.selected-row[data-conversation-open]',
      layout_toggle_selection_params_value: [LIST_LANE_PARAM].to_json,
      layout_toggle_storage_key_value: conversation_list_above? ? 'layoutState:all_conversations' : 'layoutState:conversations',
      index_page_param_name_value: LIST_LANE_PARAM,
      index_page_frame_id_value: LIST_LANE_FRAME_ID,
      index_page_content_selector_value: '.inbox-lane-content',
      index_page_placeholder_class_value: 'inbox-lane-hint',
      index_page_placeholder_title_value: t('views.organisations.conversations.lane.empty_title'),
      index_page_selected_row_selector_value: '.selected-row[data-conversation-open]',
      index_page_skip_if_content_visible_value: 'true',
      index_url: conversation_list_path,
      lane_params: lane_params_json(selection: [LIST_LANE_PARAM], form: %w[new])
    )
  end

  # The mount around the rows of the list that keeps them current
  # (conversation-list-live): the address the list asks for its rows again, and the
  # number of unread conversations the rows were drawn with. The script hears the
  # count of the navigation change (notifications:count-updated) and asks when its
  # number of messages is another one than this.
  #
  # Above the organisations no such number stands on the page (the level's sidebar
  # counts per organisation and announces nothing), so the mount names none: the list
  # asks when the tab is looked at again, after a reply the reader sent from its lane and
  # after a read booked there. The mount also names the list (#conversation_list_scope).
  def conversation_list_live_data
    {
      controller: 'conversation-list-live',
      conversation_list_scope: conversation_list_scope,
      conversation_list_live_url_value: conversation_list_live_path,
      conversation_list_live_messages_value: (sidebar_unread.messages_count unless conversation_list_above?)
    }.compact
  end

  # The address the open list asks for its rows again: this page's own, as it was
  # asked (the page of the list, the page size, the viewport), with live=1, which
  # says that the page asks by itself and not the person
  # (Rack::Attack.conversation_list_live?). Written by the server and never put
  # together from the address bar: while a visit is under way the bar already
  # names the next page.
  def conversation_list_live_path
    query = request.query_parameters.merge('live' => '1')
    "#{conversation_list_path}?#{query.to_query}"
  end

  # What makes a row of the list the opener of its conversation (list-row, the one
  # opener of a list with a lane): the list's own address with the conversation named,
  # loaded into the lane's frame. The frame is named on the link as well, so the draft
  # guard hears the click before the row opens anything.
  def conversation_row_data(conversation)
    {
      conversation_open: true,
      turbo_frame: LIST_LANE_FRAME_ID,
      controller: 'list-row',
      action: 'click->list-row#click',
      list_row_url_value: conversation_in_list_path(conversation),
      list_row_id_value: conversation.id,
      list_row_param_value: LIST_LANE_PARAM,
      list_row_params_value: [LIST_LANE_PARAM].to_json,
      list_row_frame_value: LIST_LANE_FRAME_ID
    }
  end

  # What makes the "+" of the list open the form in the lane (lane-link): the address
  # gets ?new=conversation and loses the open conversation, and the message field takes
  # the focus once the form stands.
  def conversation_compose_link_data
    {
      conversation_new: true,
      turbo_frame: LIST_LANE_FRAME_ID,
      controller: 'lane-link',
      action: 'click->lane-link#click',
      lane_link_url_value: conversation_list_path,
      lane_link_frame_value: LIST_LANE_FRAME_ID,
      lane_link_set_value: { new: InboxLane::NEW_CONVERSATION }.to_json,
      lane_link_remove_value: [LIST_LANE_PARAM].to_json,
      lane_link_focus_value: '#conversation_body'
    }
  end

  # "Du: ..." or "<name>: ...": the newest message of a conversation as a list names it
  # under the conversation, nil without a text. One wording for every list that does
  # (today the list of the conversations; the line itself is read by
  # Conversations::LastMessages). An author whose account was erased is no longer
  # loaded: viewer_display_name names them as unknown, as the conversation's page does.
  def conversation_last_line(text:, author:, own:, organisation_id:)
    return if text.blank?

    who = own ? t('views.organisations.conversations.shared.you') : conversation_person_name(author, organisation_id)
    t('views.organisations.notifications.item.conversation_last_line', author: who, text: text)
  end

  # A project in the form of the label: its name, and that it is archived where it
  # is (the label there is may stand on an archived project, ConversationHead).
  def conversation_label_option(project)
    return project.name unless project.archived?

    t('views.organisations.conversations.head.archived_project', project: project.name)
  end

  # A system entry that says who added or removed whom (the two events of
  # "+ Person"); its sentence names both, read now.
  def conversation_people_event?(post)
    Conversations::Timeline::PEOPLE_EVENTS.include?(post.system_event)
  end

  # The answers that are drawn into the opening that asked, by the token it sent:
  # a reply, a timeline page, and what the head of a conversation sends (its
  # title and label, archive and mute, the participants panel and its changes),
  # "Erneut einladen" of the waiting line, whose answer draws the notice
  # above the reply field of that opening again, and the decision on a successor
  # proposed in that notice. Every other request draws a new opening.
  OPENING_ANSWERS = %w[create timeline update archive unarchive mute unmute new destroy resend accept decline].freeze

  # Every opening owns its replies and timeline pages. A late answer must not
  # touch another conversation, or a fresh draft after reopening the same one.
  # This is presentation identity only; the controllers still ask the read rule.
  def conversation_view_token
    @conversation_view_token ||= begin
      token = params[:conversation_view]
      if OPENING_ANSWERS.include?(action_name) && token.is_a?(String) && token.match?(/\A[0-9a-f]{32}\z/)
        token
      else
        SecureRandom.hex(16)
      end
    end
  end

  def conversation_stream_target(conversation, id)
    "[data-conversation-id='#{conversation.id}'][data-conversation-view='#{conversation_view_token}'] ##{id}"
  end

  # The sentence of a successor proposal in the notice above the reply field
  # (_alone), in the reader's spelling: who proposes whom, and that the
  # candidate then reads the whole history; an admin who proposed themselves
  # wants to join. ConversationMailer#successor_proposed words its mail the same.
  def conversation_successor_sentence(proposal)
    scope = 'views.organisations.conversations.alone.successor'
    proposer = viewer_display_name(proposal.proposed_by)
    return t("#{scope}.self_proposed", proposer: proposer) if proposal.self_proposed?

    candidate = proposal.candidate
    t("#{scope}.proposed", proposer: proposer, candidate: viewer_display_name(candidate),
                           first_name: candidate.first_name.presence || viewer_display_name(candidate))
  end

  # The title line of the notice above the reply field of a conversation nobody
  # else reads (_alone): who left, when their leaving left the reader alone
  # (Conversation#departure_that_left_alone), in the reader's spelling; else the
  # line that names nobody (a deactivation, an invitation whose period ended, an
  # account erased since, which the mail leaves out as well).
  def conversation_alone_title(conversation)
    departed = conversation.departure_that_left_alone(current_user)&.subject_user
    return t('views.organisations.conversations.alone.nobody') unless departed

    t('views.organisations.conversations.show.system_entries.membership_ended', name: viewer_display_name(departed))
  end

  # The others in a conversation, in the reader's spelling of names. Everybody
  # with a participant row: a conversation loaded with its people
  # (Conversation.with_people) costs no query here.
  def conversation_other_people(conversation)
    conversation.people.reject { |person| person.id == current_user.id }
  end

  # The names carry "(Gast)" at a participant whose role takes no seat in the
  # conversation's organisation (ConversationGuestsHelper).
  def conversation_people_names(conversation)
    organisation_id = conversation_organisation_id(conversation)
    conversation_other_people(conversation).map { |person| conversation_person_name(person, organisation_id) }.to_sentence
  end

  def conversation_audience(conversation)
    organisation_id = conversation_organisation_id(conversation)
    others = conversation_other_people(conversation).map { |person| conversation_person_name(person, organisation_id) }
    ([t('views.organisations.conversations.shared.you')] + others).to_sentence
  end

  # What a conversation is called for its reader: its title, else the others
  # who take part.
  def conversation_name(conversation)
    conversation.title.presence || conversation_people_names(conversation).presence ||
      t('views.organisations.conversations.shared.untitled')
  end

  # The stamp of a conversation whose newest post stands at `position`, 0 for
  # none (Conversations::LiveSignal.stamp). Every post on a page carries the
  # stamp of its own position, so the newest post on the page is the stamp of
  # what the page shows, whichever answer drew it; the live signal carries the
  # stamp of the newest post of the conversation.
  def conversation_live_stamp(conversation_id, position)
    Conversations::LiveSignal.stamp(conversation_id: conversation_id, position: position.to_i)
  end

  # Where a page of a conversation listens for its live signal: the channel
  # that asks the read rule before it streams (Conversations::LiveChannel). The
  # page names the conversation and carries no signed stream name: one signed
  # by Turbo would open the stream without the rule, for good, to whoever
  # copied it.
  def conversation_live_source(conversation)
    tag.turbo_cable_stream_source(channel: Conversations::LiveChannel.name, data: { conversation_id: conversation.id })
  end

  # What the link "Übersetzen" at a message needs, nil for a message that gets
  # none. A message somebody else wrote gets it when a translation into the
  # reader's language is kept at it, or when the text reads as another language
  # than the reader's (Translations::ForeignText, a guess made here, without a
  # provider) and the organisation's AI can translate. One's own message never
  # gets it, nor does a system entry.
  #   kept      the kept translation, which the page then holds (the click asks nobody)
  #   language  the reader's language, a code
  #   url       the door of this message (Conversations::PostTranslation)
  def conversation_post_translation(post)
    return nil unless post.message? && post.user_id != current_user.id

    language = current_user.language_preference
    kept = post.translation_into(language)
    return nil unless kept || conversation_post_translatable?(post, language)

    { kept: kept, language: language, recipient: (conversation_translation_recipient unless kept),
      url: organisation_conversation_post_translation_path(current_organisation, post.conversation_id, post) }
  end

  def conversation_translation_labels
    Translations::Languages.codes.index_with do |code|
      language = Translations::Languages.label(code)
      { action: t('components.translate.action', language: language), translated: t('components.translate.translated', language: language) }
    end
  end

  # The calendar day a post was written on, in the zone its clock is shown in.
  def conversation_post_day(post)
    post.created_at.to_date
  end

  # The posts that open a day among the posts one answer draws, by id: the
  # first one, and every one written on another day than the post before it.
  # A post carries the line of its day with it, shown or not, because posts
  # reach a page in several answers (the page, older ones on top, a reply, a
  # live load) and the first post of an answer cannot know what stands before
  # it on the page. So an answer says the line too often, never too rarely,
  # and the page takes back the one a neighbour already says
  # (conversation_days_controller.js).
  def conversation_day_openers(posts)
    posts.chunk_while { |earlier, later| conversation_post_day(earlier) == conversation_post_day(later) }
         .to_set { |day_posts| day_posts.first.id }
  end

  # The time at a post: the clock alone, because the line of its day says the
  # date (shared/_day_line). The whole moment stays in the title.
  def conversation_post_clock(post)
    tag.time(post.created_at.strftime('%H:%M'), class: 'text-xs text-muted', datetime: post.created_at.iso8601,
                                                title: t('views.organisations.conversations.show.written_at',
                                                         time: l(post.created_at, format: :stamp)))
  end

  # Whether Enter sends: on a desk it does (Shift+Enter is a new line), on a
  # phone Enter is a new line and the button sends.
  def conversation_enter_sends?(viewport_mode)
    viewport_mode != 'mobile'
  end

  # A wait of the mail about new messages in words ("5 Minuten", "eine
  # Stunde"), read from Conversations::MailJob (FIRST_WAIT, AWAY_WAIT): the
  # settings page says what the job does, like the line under one's own message.
  def conversation_mail_wait(duration)
    scope = 'views.organisations.notifications.preferences.conversations.waits'
    seconds = duration.to_i
    return t("#{scope}.hours", count: seconds / 1.hour) if (seconds % 1.hour).zero?

    t("#{scope}.minutes", count: seconds / 1.minute)
  end

  private

  def conversation_translation_recipient
    @conversation_translation_recipient ||= Lalabase::Llm::Factory.translation_recipient(current_organisation)
  end

  # The AI of this organisation can translate (the registry row the translate
  # button of the reply field asks; the organisation keeps the answer for the
  # request), and the text reads as another language than the reader's.
  def conversation_post_translatable?(post, language)
    current_organisation.ai_available_for?(Neo::Translate::SourceComponent::FEATURE).available? &&
      Translations::ForeignText.call(text: post.plain_text_version, language: language)
  end
end
