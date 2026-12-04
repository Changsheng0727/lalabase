# frozen_string_literal: true

module Organisations
  # The conversations of one organisation for a person who takes part in them:
  # the list, one conversation with its posts a page at a time, the form that
  # starts one, and the read of what was shown.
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
  class ConversationsController < BaseController
    include ConversationsSwitch
    include Pageable
    include ViewportSwitchable

    # On a live answer: more posts stand behind the page it brings
    # (conversation_live_controller asks again).
    LIVE_NEWER_HEADER = 'X-Conversation-Newer'

    # A cursor that is no position: the address does not exist.
    rescue_from Conversations::Timeline::InvalidCursor do
      skip_authorization
      head :not_found
    end

    # What an open conversation sends by itself is the page's, not the
    # person's: the live load, and the read of a post a live load drew
    # (PATCH read?live=1). Neither keeps a session alive nor says the person
    # was here. Otherwise colleagues who write now and then would hold an
    # abandoned page signed in for good, and the warning before the timeout
    # would never come. Said before anything loads the user (the locale does),
    # as in SessionTouchController: Devise still ends a session that timed out,
    # and leaves last_request_at alone. With Rack::Attack in front its bucket
    # loads the user even earlier and says the same
    # (Rack::Attack.conversation_live_user).
    prepend_before_action :leave_session_untouched, if: :sent_by_the_page?
    skip_before_action :touch_last_seen, if: :sent_by_the_page?

    before_action :set_viewport_mode
    before_action :set_conversation, only: %i[show timeline read]

    def index
      @pagy, @conversations = paginate(policy_scope(Conversation).with_people.order(last_post_at: :desc, id: :desc))
      @unread = unread_counts(@conversations)
    end

    def show
      authorize @conversation
      @page = Conversations::Timeline.call(conversation: @conversation, user: current_user)
      @read_position = @conversation.read_position_of(current_user)
      @label_project = label_project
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
    # an id alone never yields a name.
    def recipients
      authorize Conversation, :create?
      prepare_form
      chosen = chosen_recipient_ids
      kept = @recipients.map(&:id) & chosen
      @form = { recipient_ids: kept }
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
        format.turbo_stream do
          # Both numbers of the navigation, counted after the read was booked.
          render partial: 'notifications/unread_count_streams', formats: :turbo_stream,
                 locals: sidebar_unread.stream_locals
        end
        format.any { head :no_content }
      end
    end

    private

    # The conversation in the frame the lane of an inbox holds (Inbox::ObjectFrame, as a
    # note or a document is drawn there): the one partial of the page without the page's
    # head, crumb and width. The frame's id is the constant the lane holds, never a
    # parameter: whatever an address names, the answer fills that one frame.
    def render_lane_frame
      render html: helpers.turbo_frame_tag(Inbox::ObjectFrame::FRAME_ID) {
        helpers.render(partial: 'organisations/conversations/conversation',
                       locals: { conversation: @conversation, page: @page, read_position: @read_position,
                                 label_project: @label_project, viewport_mode: @viewport_mode, in_lane: true })
      }, layout: false
    end

    # Asked for by the live signal, not by a click: what the answer leaves alone.
    def live_load?
      Rack::Attack.conversation_live_load?(request)
    end

    # A live load, or the read of a post a live load drew. One answer for the
    # buckets of Rack::Attack and for the session.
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
      params.fetch(:conversation, {}).permit(:title, :body, :project_id, recipient_ids: [])
    end

    def prepare_form
      @recipients = Conversations::Recipients.for(user: current_user, organisation: current_organisation)
                                             .order(:first_name, :last_name, :id).to_a
      @projects = policy_scope(Project).active.order(:name).to_a
      @form = conversation_params
    end

    # The inbox lane the form was sent from (a hidden field of the form in a lane), or nil
    # for the form's own page.
    def compose_lane
      lane = params[:lane]
      lane if InboxLane::COMPOSE_LANES.include?(lane)
    end

    # Where a started conversation is shown: its page, or, for the form in a lane, the
    # lane of the inbox it came from with the new conversation open (?conversation=: the
    # starter has no row until somebody answers). The frame of the lane follows this
    # answer, and the inbox address becomes this one.
    def after_start_path(conversation)
      case compose_lane
      when 'organisation'
        organisation_notifications_path(current_organisation, **lane_list.except(:org), conversation: conversation.id)
      when 'above' then all_inboxes_path(**lane_list.except(:project_id), conversation: conversation.id)
      else organisation_conversation_path(current_organisation, conversation)
      end
    end

    # The list state of the inbox the form was sent from (InboxLane.list_state).
    def lane_list
      @lane_list ||= InboxLane.list_state(params[:list]).symbolize_keys
    end

    # A refused form in a lane: drawn again in the lane, with its text and why.
    def render_compose_lane
      @compose = InboxLane.compose_state(
        organisation: current_organisation, lane: compose_lane, recipients: @recipients, projects: @projects,
        form: @form, error: @form_error, list: lane_list,
        organisations: (Conversations.organisations_for(current_user).to_a if compose_lane == 'above')
      )
      render partial: 'organisations/notifications/pane_compose', layout: false, status: :unprocessable_content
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

    # The project a conversation is labelled with, only for a reader who may see
    # that project: the label is its creator's, and gives no right.
    def label_project
      return nil unless @conversation.project_id

      policy_scope(Project).find_by(id: @conversation.project_id)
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
