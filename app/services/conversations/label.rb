# frozen_string_literal: true

# The project label of one conversation as one reader sees it: for the head of
# the conversation (ConversationHead) and for the change of it
# (Actors::ChangeConversationHead), so both read one rule.
#
# * The label is shown only to a reader who may see its project
#   (ProjectPolicy::Scope): the label is somebody's, and gives no right. A
#   label on an archived project stays shown to whoever may see that project.
# * A reader labels with a project they may see that is not archived (the form
#   that starts a conversation offers the same), or takes the label off.
# * The label there is may be sent back unchanged, archived or not: the form
#   shows it chosen, and saving it as it stands changes nothing.
# * A label the reader cannot see is neither replaced nor taken off by them.
#
# Runs under the tenant of the conversation.
#
# Entry point: for
module Conversations
  class Label
    # What a value of the form names when the reader may not label with it.
    REFUSED = :refused

    def self.for(conversation:, user:)
      new(conversation: conversation, user: user)
    end

    def initialize(conversation:, user:)
      @conversation = conversation
      @user = user
    end

    # The labelled project, only for a reader who may see it.
    def project
      return @project if defined?(@project)

      @project = (visible_projects.find_by(id: @conversation.project_id) if @conversation.project_id)
    end

    # A label stands that the reader cannot see.
    def hidden?
      @conversation.project_id.present? && project.nil?
    end

    # The projects the reader may label with, by name.
    def choices
      visible_projects.active.order(:name)
    end

    # The project a value of the form names, nil to take the label off, or
    # REFUSED: a project the reader may not label with (not one they may see,
    # archived and not the label there is, unknown, malformed), and any change
    # of a label they cannot see.
    def resolve(value)
      return REFUSED if hidden?
      return if value.blank?
      return project if project && value.to_s.downcase == project.id

      choices.find_by(id: value.to_s) || REFUSED
    end

    private

    def visible_projects
      ProjectPolicy::Scope.new(@user, Project).resolve
    end
  end
end
