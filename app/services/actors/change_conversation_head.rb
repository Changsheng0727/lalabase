# frozen_string_literal: true

# Changes the title or the project label of a conversation, or both (the forms
# of the "···" in its head). Only what the form sent changes.
#
# * Whoever reads the conversation may change them (ConversationPolicy#update?,
#   asked under the lock of the conversation row): a participation that ended
#   meanwhile changes nothing, and nobody changes a conversation that is
#   closed (frozen_at).
# * The label follows Conversations::Label, read under the lock, so a label that
#   changed meanwhile is judged as it stands: a project the reader may see and
#   that is not archived, the label there is sent back unchanged, or none. A
#   label the reader cannot see is neither replaced nor taken off by them. Every
#   refusal of a label is the one answer that names no project
#   (:invalid_project).
# * One update of the conversation and nothing else: no system entry, no inbox
#   row, nobody is told. The answer makes the open list beside the lane ask for
#   its rows again (ConversationHead).
#
# Lock order: the conversation row, the first lock of every write of a
# conversation.
module Actors
  class ChangeConversationHead < BaseActor
    # changes: :title and :project_id, each only when the form sent it.
    def initialize(conversation:, changes:, current_user:)
      super()
      @conversation = conversation
      @changes = changes
      @current_user = current_user
    end

    def record
      @conversation
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).update?
        refuse!(:closed) if @conversation.frozen_at

        relabel if @changes.key?(:project_id)
        @conversation.title = @changes[:title] if @changes.key?(:title)
        @conversation.save!
      end
    end

    private

    def relabel
      project = Conversations::Label.for(conversation: @conversation, user: current_user).resolve(@changes[:project_id])
      refuse!(:invalid_project) if project == Conversations::Label::REFUSED

      @conversation.project_id = project&.id
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
