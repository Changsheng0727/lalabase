# frozen_string_literal: true

module Organisations
  # The conversations of one organisation for a person who takes part in them:
  # the list, one conversation with its posts a page at a time, the form that
  # starts one, and the read of what was shown.
  #
  # The list is a list with a lane: the address names what the lane beside it
  # holds, a conversation (?conversation=<id>) or the form that starts one
  # (?new=conversation), and the lane's frame asks that same address for the
  # lane alone. The lane is the one of the inbox (InboxLane, its loaders and
  # its partials) without the rows. An id that names nothing the reader reads
  # here (unknown, somebody else's, another organisation's, malformed) is one
  # answer: the lane that says so, with the list beside it. A phone has no lane:
  # its page is the list alone, and an address that names a lane leads on to the
  # page of the conversation or of the form.
  #
  # Behind the switch (ConversationsSwitch): with conversations switched off every
  # action answers 404, also a request sent by hand.
  #
  # Who reads is Conversation.visible_to and nothing else. The list is
  # policy_scope(Conversation); one conversation is found THROUGH that scope, so
  # a conversation somebody does not take part in answers like one that does not
  # exist (404, never 403), whatever role or project right they hold. The posts
  # come through ConversationPost.visible_to (Conversations::Timeline).
  #
  # Nothing here reads a conversation for its reader: opening the page books no
  # read. The page says what it showed (PATCH read with up_to, the id of the
  # newest post it drew, sent by the conversation-read controller once that post
  # was on screen), and Actors::MarkConversationRead books up to that post.
  #
  # The open list follows what is written without a stream: no stream may
  # carry a conversation. When the count of unread conversations changes, the
  # tab is looked at again, or the reader sent a reply from the lane beside the
  # list, the page asks the list's own address with live=1
  # (conversation-list-live) and gets the list alone, through the same rule.
  class ConversationsController < BaseController
    include ConversationsSwitch
    include Pageable
    include ViewportSwitchable
    include InboxLane
    include ConversationHead

    # On a live answer: more posts stand behind the page it brings
    # (conversation_live_controller asks again).
    LIVE_NEWER_HEADER = 'X-Conversation-Newer'
    # The lane with the form that starts a conversation.
    COMPOSE_LANE = 'organisations/notifications/pane_compose'

    # A cursor that is no position: the address does not exist.
    rescue_from Conversations::Timeline::InvalidCursor do
      skip_authorization
      head :not_found
    end

    # What a page of the conversations sends by itself is the page's, not the
    # person's: the live load of a conversation, the read of a post a live
    # load drew (PATCH read?live=1), and the refetch of the open list
    # (GET ?live=1). None keeps a session alive nor says the person was here.
    # Otherwise colleagues who write now and then would hold an abandoned page
    # signed in for good, and the warning before the timeout would never
    # come. Said before anything loads the user (the locale does),
    # as in SessionTouchController: Devise still ends a session that timed out,
    # and leaves last_request_at alone. With Rack::Attack in front its bucket
    # loads the user even earlier and says the same
    # (Rack::Attack.conversation_live_user).
    prepend_before_action :leave_session_untouched, if: :sent_by_the_page?
    skip_before_action :touch_last_seen, if: :sent_by_the_page?
    # Nor does such a request store a setting of the person. The address of the
    # refetch is the address of the page that asks. A page size it names is the
    # size the list is drawn with; stored, a tab left open would put back a
    # size changed since. An address that names none draws the size stored at
    # that moment, as the page itself would.
    skip_before_action :update_items_per_page_from_params, if: :sent_by_the_page?

    include ReaderTimeZone

    before_action :set_viewport_mode
    before_action :set_conversation, only: %i[show timeline read update archive unarchive mute unmute destroy]

    helper_method :list_lane

    def index
      return render_list_alone if list_live?

      load_list_lane
      return answer_without_list { redirect_to phone_lane_page } if phone_lane_page
      return answer_without_list { render(**list_lane, layout: false) } if lane_alone?

      load_list
    end

    def show
      authorize @conversation
      @page = Conversations::Timeline.call(conversation: @conversation, user: current_user)
      set_conversation if @page.audience_changed?
      @read_position = @conversation.read_position_of(current_user)
      @head = conversation_head(@conversation)
      @panel = participants_panel_locals(@conversation) if people_panel_asked?
      render_lane_frame if params[:frame] == 'content'
    end

    # A further page of the posts, as a stream into the open page: the posts
    # before a position (older ones, on top) or behind one (what came since).
    def timeline
      authorize @conversation, :show?
      raise Conversations::Timeline::InvalidCursor if params[:before].blank? == params[:after].blank?

      @page = Conversations::Timeline.call(conversation: @conversation, user: current_user,
                                           before: params[:before], after: params[:after])
      @older = params[:before].present?
      set_conversation if !@older && @page.audience_changed?
      # Asked for by the live signal, not by a click: the answer leaves
      # seen_up_to alone, and says when more posts stand behind this page, so
      # the page asks on until it has them.
      @live = live_load? && !@older
      response.set_header(LIVE_NEWER_HEADER, '1') if @live && @page.newer?
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to organisation_conversation_path(current_organisation, @conversation) }
      end
    end

    def new
      authorize Conversation, :create?
      prepare_form
    end

    # The part of the form that belongs to this organisation, for the form's "In": whom
    # the person may write to here and the projects they may label with, as the frame the
    # form holds. The people chosen before stay chosen when they are recipients here too;
    # the others are named once, as removed. A name is only told of somebody the person
    # may write to in the organisation the form came from (`from`, one of their own):
    # an id alone never yields a name. The addresses invited so far come along
    # (invite_emails): the part keeps them as chips where the person may invite here, and
    # names them as dropped where not (_recipients_fields).
    def recipients
      authorize Conversation, :create?
      prepare_form
      chosen = chosen_recipient_ids
      kept = @recipients.map(&:id) & chosen
      @form = { recipient_ids: kept, invite_emails: Array(params.permit(invite_emails: [])[:invite_emails]) }
      render partial: 'organisations/conversations/recipients_frame', layout: false,
             locals: { recipients: @recipients, projects: @projects, values: @form,
                       dropped: dropped_recipients(chosen - kept) }
    end

    def create
      authorize Conversation, :create?
      result = Actors::StartConversation.call(organisation: current_organisation, params: conversation_params,
                                              current_user: current_user)
      if result.success?
        redirect_to after_start_path(result.resource), status: :see_other
      else
        @form_error = result.errors.to_sentence
        prepare_form
        return render_compose_in_list if compose_lane == InboxLane::MESSAGES_LANE
        return render_compose_lane if compose_lane

        render :new, status: :unprocessable_content
      end
    end

    # Books the read up to the post the page showed (up_to). Nothing is read
    # without it, and nothing behind it. The page says when that post arrived
    # by itself (live=1): the read is booked the same, and is not the person's
    # activity (sent_by_the_page?).
    def read
      authorize @conversation, :read?
      result = Actors::MarkConversationRead.call(conversation: @conversation, current_user: current_user,
                                                 up_to: params[:up_to].to_s)
      return head(result.code == :forbidden ? :not_found : :unprocessable_content) unless result.success?

      respond_to do |format|
        # The row of this conversation in the list beside the lane, and both numbers of
        # the navigation: everything read after the read was booked (read.turbo_stream).
        format.turbo_stream do
          load_read_row if read_list_scope
          render :read
        end
        format.any { head :no_content }
      end
    end

    # The title and the label, from the forms of the "···"
    # (Actors::ChangeConversationHead, which asks the read rule again under the
    # lock of the conversation row: a participation that ended meanwhile changes
    # nothing, and is answered with the 404). Only what the form sent changes. A
    # refusal keeps its form open with why. The fields come as a form, or the
    # request is a 400.
    def update
      authorize @conversation
      changes = head_change_fields
      result = Actors::ChangeConversationHead.call(conversation: @conversation, changes: changes,
                                                   current_user: current_user)
      return if answered_head_failure?(result)

      error = result.errors.to_sentence unless result.success?
      answer_head_change(error: error, open: (head_change_form(changes) if error))
    end

    # Deletes the conversation for everybody in it, from the "···" of its head
    # (Actors::DestroyConversation, which asks ConversationPolicy#destroy? under the
    # lock of the row). A reader who may not delete, a participation that ended
    # meanwhile and a second delete are the 404 of a conversation that does not
    # exist, never a 403; an unexpected error is a 500 without its text. The answer
    # is the list the page belongs to (#after_delete_path), with a line that says so.
    def destroy
      authorize @conversation, :show?
      result = Actors::DestroyConversation.call(conversation: @conversation, current_user: current_user)
      raise ActiveRecord::RecordNotFound if result.code == :forbidden
      return head(:internal_server_error) unless result.success?

      redirect_to after_delete_path, status: :see_other,
                                     notice: t('controllers.conversations.destroy.deleted')
    end

    # The person's own archive: the conversation leaves their list ("Alle") for
    # "Archiviert", until a new message brings it back (one's own as well),
    # unless the person muted it.
    def archive
      archived(true)
    end

    def unarchive
      archived(false)
    end

    # The person's own mute: no inbox row for a new message.
    def mute
      muted(true)
    end

    def unmute
      muted(false)
    end

    private

    def archived(value)
      authorize @conversation, :archive?
      result = Actors::ArchiveConversation.call(conversation: @conversation, current_user: current_user, archived: value)
      head_actor_answer(result, counts: true)
    end

    def muted(value)
      authorize @conversation, :mute?
      result = Actors::MuteConversation.call(conversation: @conversation, current_user: current_user, muted: value)
      head_actor_answer(result)
    end

    # A refusal because the person reads the conversation no more is the 404, an
    # unexpected error a 500 (ConversationHead#answered_head_failure?). Mute and
    # archive have no form to show another reason at: the head is drawn as it
    # stands, and says why below the marks (_head_details).
    def head_actor_answer(result, counts: false)
      return if answered_head_failure?(result)

      answer_head_change(error: (result.errors.to_sentence unless result.success?), locals: { counts: counts })
    end

    # The form of the head a refused change came from.
    def head_change_form(changes)
      changes.key?(:project_id) ? 'project' : 'title'
    end

    # What the forms of the "···" sent: a title, a label, or both. Fields that
    # are no form (a text, a list) name no change and are refused as a request.
    def head_change_fields
      fields = params.fetch(:conversation, {})
      raise ActionController::BadRequest unless fields.is_a?(ActionController::Parameters)

      fields.permit(:title, :project_id).to_h.symbolize_keys
    end

    # What the lane of the list holds, by its address, in the states of InboxLane: a
    # conversation (:kind), the form (:compose), or :missing for an id that names nothing
    # the reader reads here. Without a lane parameter, and for a form the person may not
    # send, there is no lane.
    def load_list_lane
      if conversation_lane_param?
        @pane_state = :missing
        load_conversation_lane_by_id
      elsif compose_lane_param?
        # list: this page's address keeps no list state for the form to carry back.
        load_compose_lane(lane: InboxLane::MESSAGES_LANE, list: {})
      end
    end

    # The frame of the lane asked: the answer is the lane alone.
    def lane_alone?
      turbo_frame_request_id == ConversationsHelper::LIST_LANE_FRAME_ID
    end

    # An answer of the list's address that draws no list: the lane alone, or the way on
    # for a phone. The lane's loader asked the rule or the policy for what it shows, so
    # the list's own scope is not asked.
    def answer_without_list
      skip_policy_scope
      yield
    end

    # What draws the lane, as the arguments of a render: for the page and for the lane
    # alone. Only a conversation that was found and the form are drawn as what they are;
    # every other state of a named lane is the one missing answer, so a conversation never
    # tells that it exists to somebody who does not read it.
    def list_lane
      case @pane_state
      when :kind
        { partial: 'organisations/conversations/lane',
          locals: { kind: @lane_kind, eyebrow: current_organisation.name, frame_path: lane_frame_path } }
      when :compose then { partial: COMPOSE_LANE }
      when nil then { partial: 'organisations/conversations/lane_empty' }
      else { partial: 'organisations/conversations/lane_missing' }
      end
    end

    # What the lane's frame asks for: the conversation, and in the handover list the
    # conversation with its participants panel (people=1), where the person adds whom
    # it is handed to.
    def lane_frame_path
      return @lane_kind.frame_path unless ConversationsHelper.handover_list?(request)

      Inbox::ObjectFrame.full_path(@lane_kind.target, organisation: current_organisation.id, project: nil,
                                                      frame: 'content', frame_id: Inbox::ObjectFrame::FRAME_ID,
                                                      ConversationsHelper::PEOPLE_PARAM => ConversationsHelper::PEOPLE_VALUE)
    end

    # people=1 (a row of the handover list leads there): the participants panel is
    # drawn with the page, where the reader may add somebody.
    def people_panel_asked?
      params[:people] == ConversationsHelper::PEOPLE_VALUE && policy(@conversation).add_participant?
    end

    # A phone has no lane. An address that names one leads on: to the page of the
    # conversation, or of the form. A conversation the reader does not read leads
    # nowhere; the list is drawn, as for an id that names nothing.
    def phone_lane_page
      return unless @viewport_mode == 'mobile'

      case @pane_state
      when :kind
        organisation_conversation_path(current_organisation, @lane_kind.target, viewport: 'mobile', **phone_panel)
      when :compose then new_organisation_conversation_path(current_organisation)
      end
    end

    # From the handover list a phone opens the conversation with its participants
    # panel, as the lane of the desk does (#lane_frame_path).
    def phone_panel
      return {} unless ConversationsHelper.handover_list?(request)

      { ConversationsHelper::PEOPLE_PARAM.to_sym => ConversationsHelper::PEOPLE_VALUE }
    end

    # The list alone, for the page that asked for its rows again by itself: the one
    # element the page draws them in (the partial the page renders too), read through
    # the rule like the page. No layout and no lane: the lane is not asked about, so
    # the address of a conversation named beside live=1 is looked up nowhere, and no
    # row is marked as the open one. The opener of a row marks it from the address of
    # the page when it connects (list-row).
    def render_list_alone
      load_list
      render partial: 'organisations/conversations/list', formats: [:html], layout: false,
             locals: { conversations: @conversations, unread: @unread, last_messages: @last_messages,
                       pagy: @pagy, viewport_mode: @viewport_mode, open: nil }
    end

    # The rows of the list, through the rule, with what each of them shows: the people,
    # the reader's unread count and the newest message, each read once for the page.
    # A page behind the end is the last page: the open list asks for its own page
    # again, and a list that got shorter meanwhile (a participation ended) would
    # otherwise say "no conversations" beside conversations, without a link back.
    # "Alle" leaves out what the person archived, "Archiviert" (?archived=1) lists
    # that alone, the handover list (?handover=1, which wins where the address names
    # both) the conversations in which at most one other person would stay without the
    # reader: each narrows the rule, none opens anything.
    def load_list
      readable = policy_scope(Conversation)
      readable = if ConversationsHelper.handover_list?(request)
                   readable.short_without(current_user)
                 elsif ConversationsHelper.archived_list?(request)
                   readable.archived_by(current_user)
                 else
                   readable.not_archived_by(current_user)
                 end
      @pagy, @conversations = paginate(readable.with_people.order(last_post_at: :desc, id: :desc), past_end: :last)
      @unread = unread_counts(@conversations)
      @last_messages = last_messages(@conversations)
    end

    # The conversation as a row of the list, for the answer of a read: found through the
    # rule again, with its people (the write locked the record, which drops what was
    # loaded with it), and with the reader's unread count and the newest message as they
    # stand after the read. No row for somebody who reads the conversation no longer.
    # Drawn into the list the read named (#read_list_scope) and no other.
    def load_read_row
      @listed = policy_scope(Conversation).with_people.find_by(id: @conversation.id)
      return unless @listed

      @list_scope = read_list_scope
      @unread = unread_counts([@listed])
      @last_messages = last_messages([@listed])
    end

    # The list beside the lane the read was sent from, by the token its page gave it
    # (ConversationsHelper#conversation_list_scope, `list_scope` of the read). nil for a
    # read that names none (the conversation's own page, a phone) or names it in another
    # form: such a read draws no row. The token goes into a selector, so nothing but its
    # own form is taken.
    def read_list_scope
      scope = params[:list_scope]
      scope if scope.is_a?(String) && scope.match?(ConversationsHelper::LIST_SCOPE_FORMAT)
    end

    # The newest message of each conversation, read once for all of them.
    def last_messages(conversations)
      Conversations::LastMessages.call(user: current_user, conversation_ids: conversations.map(&:id))
    end

    # The conversation in the frame the lane of an inbox holds (Inbox::ObjectFrame, as a
    # note or a document is drawn there): the one partial of the page without the page's
    # head, crumb and width. The frame's id is the constant the lane holds, never a
    # parameter: whatever an address names, the answer fills that one frame.
    def render_lane_frame
      render html: helpers.turbo_frame_tag(Inbox::ObjectFrame::FRAME_ID) {
        helpers.render(partial: 'organisations/conversations/conversation',
                       locals: { conversation: @conversation, page: @page, read_position: @read_position,
                                 head: @head, viewport_mode: @viewport_mode, in_lane: true, panel: @panel })
      }, layout: false
    end

    # Asked for by the live signal, not by a click: what the answer leaves alone.
    def live_load?
      Rack::Attack.conversation_live_load?(request)
    end

    # The open list asks for its rows again by itself (GET ?live=1): the answer is
    # the list alone. The page says so in the address, and the one predicate that
    # picks the bucket and leaves the session alone reads it there.
    def list_live?
      Rack::Attack.conversation_list_live?(request)
    end

    # A live load, the read of a post a live load drew, or the refetch of the
    # open list. One answer for the buckets of Rack::Attack and for the session.
    def sent_by_the_page?
      Rack::Attack.conversation_live_request?(request)
    end

    def leave_session_untouched
      request.env['devise.skip_trackable'] = true
    end

    # Through the rule: somebody who does not read the conversation gets the 404
    # of a conversation that does not exist.
    def set_conversation
      @conversation = policy_scope(Conversation).with_people.find(params[:id])
    end

    def conversation_params
      params.fetch(:conversation, {}).permit(:title, :body, :project_id, recipient_ids: [], invite_emails: [])
    end

    # The people come with their pictures: "An" draws a row with an avatar for each.
    def prepare_form
      @recipients = Conversations::Recipients.for(user: current_user, organisation: current_organisation)
                                             .includes(avatar_attachment: :blob)
                                             .order(:first_name, :last_name, :id).to_a
      @projects = policy_scope(Project).active.order(:name).to_a
      @form = conversation_params
    end

    # The lane the form was sent from (a hidden field of the form in a lane: an inbox, or
    # the list of the conversations), or nil for the form's own page.
    def compose_lane
      lane = params[:lane]
      lane if InboxLane::COMPOSE_LANES.include?(lane)
    end

    # Where a started conversation is shown: its page, or, for the form in a lane, a
    # list of the conversations with the new conversation in its lane.
    #   the list's own form   (MESSAGES_LANE) leaves the frame
    #                         (organisations/conversations/_compose), so its answer is
    #                         the page: the list with the new conversation as a row, and
    #                         it open in the lane.
    #   above the organisations (ABOVE_LANE) the list there, GET /conversations, as it
    #                         was narrowed (#above_list_state). That form leaves the
    #                         frame too: the answer is that page, at the first page of its
    #                         list, where the new conversation is the first row. The
    #                         session keeps its organisation.
    #   an inbox              draws the form no longer, but a tab that was open before
    #                         still sends the lane value of its inbox (or `above`, the
    #                         word of the inbox above the organisations) from inside the
    #                         frame of its lane. That frame follows this answer, and the
    #                         lists' lanes have a frame of the same id: the old tab's
    #                         lane draws the new conversation. Led back to the inbox, it
    #                         drew the missing lane for a conversation that was written.
    # The address is built here and not by the page-aware helper of the lists: where the
    # answer leads is decided by the place the form names, never by the page it was sent
    # from.
    def after_start_path(conversation)
      lane = { ConversationsHelper::LIST_LANE_PARAM => conversation.id }
      case compose_lane
      when nil then organisation_conversation_path(current_organisation, conversation)
      when InboxLane::ABOVE_LANE then all_conversations_path(lane.merge(above_list_state))
      else organisation_conversations_path(current_organisation, lane)
      end
    end

    # Where a deleted conversation leads: the list the page belongs to. From the lane
    # above the organisations (the page that sent the delete is GET /conversations,
    # ApplicationController#page_above_organisations?) that list, narrowed as it was;
    # from anywhere else the list of this organisation, as it opens. Not the archive and
    # not the handover list: the conversation stood in one of them, and the plain list
    # is where the line that says it is gone reads as an answer.
    def after_delete_path
      return organisation_conversations_path(current_organisation) unless page_above_organisations?

      all_conversations_path(**deleted_from_narrowing)
    end

    # The organisation the list above the organisations was narrowed to, read from the
    # address of the page the delete was sent from: an id or nothing. Which organisation
    # that list shows is asked there again (AllConversationsController).
    def deleted_from_narrowing
      named = Rack::Utils.parse_query(URI.parse(request.referer.to_s).query.to_s)['org']
      chosen = Lalabase::Uuid.dashed(named) if named.is_a?(String)
      chosen ? { org: chosen } : {}
    rescue URI::InvalidURIError
      {}
    end

    # The list state of the inbox the form was sent from (InboxLane.list_state), for a
    # refused form that is drawn again in that lane.
    def lane_list
      @lane_list ||= InboxLane.list_state(params[:list]).symbolize_keys
    end

    # The list state the form above the organisations carries: the organisation its
    # list was narrowed to (`list[org]`) and nothing else, an id or nothing. Which
    # organisation that page lists is asked there again
    # (Conversations::AcrossOrganisations).
    def above_list_state
      raw = params[:list].respond_to?(:permit) ? params[:list].permit(:org)[:org] : nil
      chosen = Lalabase::Uuid.dashed(raw)
      chosen ? { 'org' => chosen } : {}
    end

    # A refused form of the list of the conversations: the page again, with the form in
    # its lane, its text and why. The page and not the lane alone, because this form
    # leaves the frame.
    def render_compose_in_list
      @compose = InboxLane.compose_state(
        organisation: current_organisation, lane: InboxLane::MESSAGES_LANE, recipients: @recipients, projects: @projects,
        form: @form, error: @form_error, list: {}
      )
      @pane_state = :compose
      load_list
      render :index, status: :unprocessable_content
    end

    # A refused form of a lane whose page this controller does not draw (the list above
    # the organisations, an inbox of a tab that was open before): the lane again, with the
    # form, its text and why. Above the organisations "In" stays a choice while there is
    # one, with this organisation chosen, and the form keeps the narrowing of its list.
    #
    # The form above the organisations is sent to the whole page, so the lane goes back
    # into its frame by a stream. A form sent from inside the frame (an old tab) gets the
    # lane as that frame's answer, as before.
    def render_compose_lane
      above = compose_lane == InboxLane::ABOVE_LANE
      choice = above ? Conversations.organisations_for(current_user).to_a : []
      @compose = InboxLane.compose_state(
        organisation: current_organisation, lane: compose_lane, recipients: @recipients, projects: @projects,
        form: @form, error: @form_error, list: above ? above_list_state : lane_list,
        organisations: (choice if choice.size > 1)
      )
      return render(partial: COMPOSE_LANE, layout: false, status: :unprocessable_content) if turbo_frame_request?

      render turbo_stream: turbo_stream.replace(ConversationsHelper::LIST_LANE_FRAME_ID, partial: COMPOSE_LANE),
             status: :unprocessable_content
    end

    # The ids the form had chosen, as strings, each once.
    def chosen_recipient_ids
      Array(params.permit(recipient_ids: [])[:recipient_ids]).grep(String).compact_blank.uniq
    end

    # The people a change of "In" removed, named only as recipients of the organisation
    # the form came from, one of the person's own, read under its tenant.
    def dropped_recipients(ids)
      return [] if ids.empty?

      from = Conversations.organisations_for(current_user).find_by(id: Lalabase::Uuid.dashed(params[:from].to_s))
      return [] unless from

      ActsAsTenant.with_tenant(from) do
        Conversations::Recipients.for(user: current_user, organisation: from).where(id: ids)
                                 .order(:first_name, :last_name, :id).to_a
      end
    end

    # Unread messages per conversation, by the rule of the inbox: the person's
    # own unread row about a conversation and its count.
    def unread_counts(conversations)
      Notification.inbox_unread(current_user, current_organisation)
                  .where(notifiable_type: Notification::CONVERSATION_TYPE, notifiable_id: conversations.map(&:id))
                  .pluck(:notifiable_id, :group_count).to_h
    end
  end
end
