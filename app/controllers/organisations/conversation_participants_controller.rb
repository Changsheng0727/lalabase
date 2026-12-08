# frozen_string_literal: true

module Organisations
  # "+ Person" in the head of a conversation: the panel of who takes part, adding
  # a person (Actors::AddConversationParticipant), removing one
  # (Actors::RemoveConversationParticipant). Behind the switch like the
  # conversations themselves (ConversationsSwitch).
  #
  # The conversation is found through the rule (policy_scope), so whoever does
  # not read it gets the 404 of a conversation that does not exist, and nobody
  # is added or removed: also from a page that was open when the access went.
  # The actors ask the policy again under the lock of the conversation row.
  #
  # * The panel offers whom the form of a new conversation would offer
  #   (Conversations::Recipients), without the people who take part, and
  #   says that the person added reads everything written so far. The
  #   actor looks the id up among the same people again.
  # * A person is named by the id of their account, looked up among the people
  #   of the conversation: an id of nobody there is the 404 of nobody.
  # * The creator is never removed and nobody removes themselves; the
  #   panel offers neither, and the actor refuses both.
  #
  # The answers are drawn into the opening that asked (its conversation_view
  # token): the head again, the panel again, and a header that makes the open
  # list beside the lane ask for its rows (ConversationHead). The system entry the
  # actor writes reaches every open page through the live signal, this one
  # included, and the people line of the others is drawn again by the timeline
  # answer that brings it. Without a script the panel is a page of its own, and
  # a change leads back to the conversation. That page is an opening too (a tab
  # of its own with a script): the answer draws the panel there again.
  class ConversationParticipantsController < BaseController
    include ConversationsSwitch
    include ViewportSwitchable
    include ConversationHead

    PANEL = 'organisations/conversation_participants/panel'

    before_action :set_viewport_mode
    before_action :set_conversation

    def new
      authorize @conversation, :add_participant?
      respond_to do |format|
        format.turbo_stream { render :new, locals: { panel: panel_locals } }
        format.html { render :new, locals: { panel: panel_locals } }
      end
    end

    def create
      authorize @conversation, :add_participant?
      result = Actors::AddConversationParticipant.call(conversation: @conversation, person: chosen_user_id,
                                                       current_user: current_user)
      answer(result)
    end

    def destroy
      authorize @conversation, :remove_participant?
      person = @conversation.people.find { |each| each.id == params[:id] } || raise(ActiveRecord::RecordNotFound)
      result = Actors::RemoveConversationParticipant.call(conversation: @conversation, person: person,
                                                          current_user: current_user)
      raise ActiveRecord::RecordNotFound if !result.success? && result.code == :not_participant

      answer(result)
    end

    private

    # Through the rule, with its people: somebody who does not read the
    # conversation gets the 404 of a conversation that does not exist.
    def set_conversation
      @conversation = policy_scope(Conversation).with_people.find(params[:conversation_id])
    end

    # The person the panel's form chose. A choice that is no form (a text, a
    # list) is refused as a request; a missing or malformed id names nobody,
    # and the actor answers that.
    def chosen_user_id
      choice = params.fetch(:participant, {})
      raise ActionController::BadRequest unless choice.is_a?(ActionController::Parameters)

      value = choice[:user_id]
      value.is_a?(String) ? value : nil
    end

    # The head and the panel again: on a refusal with why, at the panel. A person
    # who reads the conversation no more gets the 404, an unexpected error is a
    # 500 (ConversationHead#answered_head_failure?).
    def answer(result)
      return if answered_head_failure?(result)

      error = result.errors.to_sentence unless result.success?
      answer_head_change(error: error) { { panel: panel_locals(error: error) } }
    end

    # What the panel shows: who takes part, whom the reader may remove, whom
    # they may add, and why a change was refused.
    def panel_locals(error: nil)
      people = @conversation.people
      taking_part = people.map(&:id)
      candidates = Conversations::Recipients.for(user: current_user, organisation: current_organisation)
                                            .where.not(id: taking_part).order(:first_name, :last_name, :id).to_a
      { people: people, creator_id: @conversation.creator_id, candidates: candidates, error: error }
    end
  end
end
