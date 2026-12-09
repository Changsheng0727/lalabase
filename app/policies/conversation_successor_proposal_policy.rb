# frozen_string_literal: true

# Who may propose a successor for the conversations of an organisation in which
# somebody is alone: an account admin of the organisation of the request
# (Organisations::ConversationSuccessionsController, the "···" of the members
# page, and Conversations::SuccessorProposalJob asks it again for the proposer).
#
# The admin term stands here and never in ConversationPolicy: proposing reads
# no conversation, and an admin learns nothing of the conversations from it,
# not a count and not an outcome. Like ConversationPolicy it never asks the
# switch: the doors that use it do (the route constraint and ConversationsSwitch,
# the members page, the job).
class ConversationSuccessorProposalPolicy < ApplicationPolicy
  def create?
    organisation.present? && user.account_admin_in?(organisation)
  end

  def new?
    create?
  end
end
