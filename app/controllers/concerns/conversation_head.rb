# frozen_string_literal: true

# What the head of an open conversation shows its reader beyond the people
# (organisations/conversations/_head_menu, _head_details), for every controller
# that draws or redraws it: the page and the lane of a conversation, the
# answers to the changes sent from the head, the participants panel.
#
# * The label is shown only to a reader who may see its project
#   (policy_scope(Project)): the label is somebody's, and gives no right.
# * Changing the label is offered to a reader who sees the label there is, and
#   has a project to choose or a label to take off; a label the reader cannot
#   see is not changed by them, neither replaced nor taken off.
# * Muted and archived are the reader's own (Conversation#muted_by?,
#   #archived_by?).
#
# The answer to a change from the head (#answer_head_change) draws the head
# again into the opening that sent it (its conversation_view token,
# ConversationsHelper#conversation_stream_target), and says in a header that
# the conversation changed: the open list beside the lane asks for its rows
# again (conversation-list-live), since a title, the people, the archive and
# the label show in a row. The conversation is found through the read rule
# again for that answer: a write locks the record, which drops what was
# loaded with it.
#
# The conversation comes through the read rule; nothing here opens it.
module ConversationHead
  extend ActiveSupport::Concern

  # On the answer to a change from the head: the list beside the lane asks for
  # its rows again (conversation_list_live_controller).
  CHANGED_HEADER = 'X-Conversation-Changed'
  # The template of that answer.
  HEAD_ANSWER = 'organisations/conversations/head'

  Head = Data.define(:label_project, :label_hidden, :projects, :muted, :archived) do
    def label_changeable?
      !label_hidden && (projects.any? || label_project.present?)
    end
  end

  private

  def conversation_head(conversation)
    label = conversation_label_project(conversation)
    hidden = conversation_label_hidden?(conversation, label)
    Head.new(label_project: label, label_hidden: hidden,
             projects: hidden ? [] : conversation_label_choices.to_a,
             muted: conversation.muted_by?(current_user), archived: conversation.archived_by?(current_user))
  end

  # The project a conversation is labelled with, only for a reader who may see it.
  def conversation_label_project(conversation)
    return unless conversation.project_id

    policy_scope(Project).find_by(id: conversation.project_id)
  end

  # A label stands that the reader cannot see.
  def conversation_label_hidden?(conversation, label = conversation_label_project(conversation))
    conversation.project_id.present? && label.nil?
  end

  # The projects a reader may label a conversation with: the ones they may see,
  # and not archived (the form that starts a conversation offers the same).
  def conversation_label_choices
    policy_scope(Project).active.order(:name)
  end

  # The answer to a change sent from the head, for the page (a stream into the
  # opening that sent it) and for a form sent without a script (the page of the
  # conversation, with what went wrong). `open` names the form of the head that
  # stays open with `error`.
  # `changed`: the conversation changed, and the list beside the lane asks
  # again. A block gives further locals of the answer, read after the
  # conversation was found again. A person who reads the conversation no more
  # gets the 404.
  def answer_head_change(error: nil, open: nil, changed: error.nil?, locals: {})
    @conversation = policy_scope(Conversation).with_people.find(@conversation.id)
    @head = conversation_head(@conversation)
    locals = locals.merge(yield) if block_given?
    response.set_header(CHANGED_HEADER, '1') if changed
    status = error ? :unprocessable_content : :ok
    respond_to do |format|
      format.turbo_stream do
        render HEAD_ANSWER, status: status,
                            locals: { conversation: @conversation, head: @head, open: open, error: error, **locals }
      end
      format.html do
        flash[:alert] = error if error
        redirect_to organisation_conversation_path(current_organisation, @conversation), status: :see_other
      end
    end
  end
end
