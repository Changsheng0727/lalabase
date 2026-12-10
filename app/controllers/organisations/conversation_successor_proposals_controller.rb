# frozen_string_literal: true

module Organisations
  # "Zustimmen" and "Ablehnen" at a successor proposed for a conversation, in
  # the notice above the reply field of the person who is alone in it
  # (Actors::DecideConversationSuccessor). Behind the switch like the
  # conversations themselves (ConversationsSwitch).
  #
  # The conversation is found through the rule (policy_scope): whoever does not
  # read it, an account admin who does not take part and the proposer get the
  # 404 of a conversation that does not exist, never a 403. The actor asks again
  # under the lock of the conversation row whether the person is alone in it and
  # whether the proposal is the open one and still stands.
  #
  # The answer is drawn into the opening that asked (its conversation_view
  # token): the head and the notice again (a refusal says why, in the notice),
  # and a header that makes the open list beside the lane ask for its rows
  # (ConversationHead). The entry of an accepted proposal reaches every open
  # page through the live signal. Without a script, a decision leads back to
  # the conversation.
  class ConversationSuccessorProposalsController < BaseController
    include ConversationsSwitch
    include ConversationHead

    before_action :set_conversation

    def accept
      decide(:accept)
    end

    def decline
      decide(:decline)
    end

    private

    # Through the rule, with its people.
    def set_conversation
      @conversation = policy_scope(Conversation).with_people.find(params[:conversation_id])
    end

    def decide(decision)
      authorize @conversation, :show?
      result = Actors::DecideConversationSuccessor.call(conversation: @conversation, proposal_id: params[:id],
                                                        decision: decision, current_user: current_user)
      return if answered_head_failure?(result)

      answer(result.success? ? nil : result.errors.to_sentence)
    end

    # The head and the notice again; a refusal says why in the notice. A person
    # who reads the conversation no more gets the 404.
    def answer(error)
      @conversation = policy_scope(Conversation).with_people.find(@conversation.id)
      response.set_header(ConversationHead::CHANGED_HEADER, '1') unless error
      respond_to do |format|
        format.turbo_stream do
          render ConversationHead::HEAD_ANSWER, status: error ? :unprocessable_content : :ok,
                                                locals: { conversation: @conversation, head: conversation_head(@conversation),
                                                          alone_error: error }
        end
        format.html do
          flash[:alert] = error if error
          redirect_to organisation_conversation_path(current_organisation, @conversation), status: :see_other
        end
      end
    end
  end
end
