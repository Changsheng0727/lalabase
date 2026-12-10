# frozen_string_literal: true

# What the head of an open conversation shows its reader beyond the people
# (organisations/conversations/_head_menu, _head_details), for every controller
# that draws or redraws it: the page and the lane of a conversation, the
# answers to the changes sent from the head, the participants panel.
#
# * The label is read through Conversations::Label, the rule the change of it
#   (Actors::ChangeConversationHead) reads as well: shown only to a reader who
#   may see its project; a label the reader cannot see is not changed by them,
#   neither replaced nor taken off.
# * Changing the label is offered to a reader who sees the label there is, and
#   has a project to choose or a label to take off. The form shows the label
#   there is chosen, also an archived one, so saving it changes nothing.
# * Muted and archived are the reader's own (Conversation#muted_by?,
#   #archived_by?). A message takes a conversation out of the archive, so the
#   answers that bring one draw both marks again (_own_state_updates).
# * Deleting it is offered where ConversationPolicy#destroy? says yes. The
#   answer to every change draws the head again and asks again: once the
#   creator is no active member, the next draw offers it to every reader.
#   The delete asks the policy once more, under the lock of the row
#   (Actors::DestroyConversation).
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
  # BaseActor answers an unexpected error with this code in production instead
  # of raising it: our failure, not the reader's.
  UNEXPECTED_CODES = %i[internal_error].freeze

  Head = Data.define(:label_project, :label_hidden, :projects, :muted, :archived, :deletable) do
    def label_changeable?
      !label_hidden && (projects.any? || label_project.present?)
    end

    # The options of the label's form: the projects to choose, and before them
    # the label there is where it is none of them (an archived project), so the
    # form shows it chosen and saving it as it stands changes nothing.
    def label_options
      return projects if label_project.nil? || projects.include?(label_project)

      [label_project, *projects]
    end
  end

  private

  # What the participants panel shows: who takes part, whom the reader may remove,
  # whom they may add, and why a change was refused. For the panel's own answers
  # (Organisations::ConversationParticipantsController) and for a conversation asked
  # with people=1, which draws the panel with the page. The conversation is one found
  # through the rule, with its people.
  def participants_panel_locals(conversation, error: nil)
    people = conversation.people
    taking_part = people.map(&:id)
    candidates = Conversations::Recipients.for(user: current_user, organisation: current_organisation)
                                          .where.not(id: taking_part).order(:first_name, :last_name, :id).to_a
    { people: people, creator_id: conversation.creator_id, candidates: candidates, error: error }
  end

  def conversation_head(conversation)
    label = Conversations::Label.for(conversation: conversation, user: current_user)
    Head.new(label_project: label.project, label_hidden: label.hidden?,
             projects: label.hidden? ? [] : label.choices.to_a,
             muted: conversation.muted_by?(current_user), archived: conversation.archived_by?(current_user),
             deletable: policy(conversation).destroy?)
  end

  # Answers an actor's failure that shows no reason at the head, and says
  # whether it did. A refusal because the person reads the conversation no
  # more (they left between the lookup and the actor's lock) is the 404 of a
  # conversation that does not exist. An unexpected error is a 500, and its
  # text stays in the log. Any other failure is a reason the caller shows.
  def answered_head_failure?(result)
    return false if result.success?
    raise ActiveRecord::RecordNotFound if result.code == :forbidden
    return false unless UNEXPECTED_CODES.include?(result.code)

    head :internal_server_error
    true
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
