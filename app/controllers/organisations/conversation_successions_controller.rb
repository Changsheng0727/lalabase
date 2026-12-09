# frozen_string_literal: true

module Organisations
  # "Nachfolge vorschlagen …" in the head of the members page: an account admin
  # names somebody whom everybody alone in a conversation of the organisation
  # may accept into it (ConversationSuccessorProposalPolicy#create?). The page
  # offers the candidates (Conversations::SuccessorCandidates); sending it
  # enqueues Conversations::SuccessorProposalJob, which writes the proposals and
  # mails the people they are for.
  #
  # Neither the page nor its answer reads a conversation: they do the same work
  # and say the same for no conversation in which somebody is alone and for
  # five, so an admin learns nothing of the conversations, not a count and not
  # an outcome. The answer says "weitergegeben", never "angekommen".
  #
  # A refusal is the page's own (Pundit, as for the other writes of the members
  # page); a candidate the select does not offer (no seat, deactivated, of
  # another organisation, nobody) draws the form again. Behind the switch like
  # the conversations themselves (ConversationsSwitch and the route constraint).
  class ConversationSuccessionsController < BaseController
    include ConversationsSwitch

    def new
      authorize ConversationSuccessorProposal, :new?
      @candidates = candidates.to_a
    end

    def create
      authorize ConversationSuccessorProposal, :create?
      candidate = candidates.find_by(id: params.dig(:conversation_succession, :candidate_id).to_s)
      return refuse unless candidate

      Conversations::SuccessorProposalJob.perform_later(current_organisation.id, candidate.id, current_user.id)
      redirect_to organisation_memberships_path(current_organisation), status: :see_other,
                                                                       notice: t('member_management.succession.proposed')
    end

    private

    def candidates
      Conversations::SuccessorCandidates.for(organisation: current_organisation)
    end

    def refuse
      @candidates = candidates.to_a
      @error = t('member_management.succession.choose_candidate')
      render :new, status: :unprocessable_content
    end
  end
end
