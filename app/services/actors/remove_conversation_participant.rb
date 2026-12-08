# frozen_string_literal: true

# Removes a person from a conversation (the participants panel of its head).
#
# * Whoever reads the conversation may remove (ConversationPolicy#remove_participant?,
#   asked under the lock of the conversation row), but never the creator
#   (otherwise the last people could leave a conversation nobody sees and
#   nobody may delete) and never themselves (there is no "leave"). Not from a
#   conversation that is closed (frozen_at): its people stay as they are.
# * A person who has no row is refused; a deactivated member, whose row waits
#   for the membership, can be removed.
# * The participation ends through Conversations::EndParticipation, the one step
#   every way out takes: read mark folded into the conversation, row deleted,
#   mute gone, a system entry of ids. The person's inbox row stays stored and
#   drops out by the read rule (A3).
# * The open pages are told after the commit. A page of the removed person asks
#   and gets the 404 of a conversation that does not exist, and leaves; its
#   stream stops at the next signal (Conversations::LiveChannel asks the rule).
#
# Lock order: the conversation row, then the participant row.
module Actors
  class RemoveConversationParticipant < BaseActor
    SYSTEM_EVENT = 'participant_removed'

    # person: the participant to remove.
    def initialize(conversation:, person:, current_user:)
      super()
      @conversation = conversation
      @person = person
      @current_user = current_user
    end

    def record
      @entry
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).remove_participant?
        refuse!(:closed) if @conversation.frozen_at
        refuse!(:creator) if @person.id == @conversation.creator_id
        refuse!(:self) if @person.id == current_user.id

        @entry = Conversations::EndParticipation.call(conversation: @conversation, user: @person,
                                                      system_event: SYSTEM_EVENT, author: current_user)
        refuse!(:not_participant) unless @entry
      end
    end

    private

    def enqueue_jobs
      conversation_id = @conversation.id
      position = @entry.position
      organisation = @conversation.organisation
      enqueue_after_commit do
        Conversations::LiveSignal.call(conversation_id: conversation_id, position: position, organisation: organisation)
      end
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
