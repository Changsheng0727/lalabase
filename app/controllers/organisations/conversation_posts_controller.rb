# frozen_string_literal: true

module Organisations
  # A reply in a conversation. Behind the switch like the conversations
  # themselves (ConversationsSwitch).
  #
  # The conversation is found through the rule (policy_scope), so a reply into a
  # conversation somebody does not read, or no longer reads, answers 404 and
  # writes nothing: also from a page that was open when the access went.
  # Actors::PostToConversation asks the policy again under the conversation lock.
  #
  # A reply reads only what its page showed: the form carries seen_up_to, the id
  # of the newest post the page drew, and `after`, that post's position. The
  # answer appends what stands behind that position, the new post and whatever
  # others wrote in the meantime, in the order of the conversation.
  class ConversationPostsController < BaseController
    include ConversationsSwitch
    include ViewportSwitchable

    before_action :set_viewport_mode
    before_action :set_conversation

    def create
      authorize @conversation, :create_post?
      result = Actors::PostToConversation.call(conversation: @conversation, params: { body: body },
                                               current_user: current_user, seen_up_to: params[:seen_up_to].presence)
      return refused(result) unless result.success?

      @page = Conversations::Timeline.call(conversation: @conversation, user: current_user, after: shown_position(result.resource))
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to organisation_conversation_path(current_organisation, @conversation), status: :see_other }
      end
    end

    private

    def set_conversation
      @conversation = policy_scope(Conversation).find(params[:conversation_id])
    end

    def body
      value = params.dig(:post, :body)
      value.is_a?(String) ? value : nil
    end

    # The position the page had shown, as the form says it; without a usable one
    # the answer is the new post alone.
    def shown_position(post)
      params[:after].to_s.match?(/\A\d{1,18}\z/) ? params[:after] : post.position - 1
    end

    # The text stays in the field and the reason stands beside it.
    def refused(result)
      @error = result.errors.to_sentence
      @body = body.to_s
      respond_to do |format|
        format.turbo_stream { render :refused, status: :unprocessable_content }
        format.html do
          redirect_to organisation_conversation_path(current_organisation, @conversation), alert: @error, status: :see_other
        end
      end
    end
  end
end
