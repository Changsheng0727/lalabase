# frozen_string_literal: true

module Organisations
  # "Um Übergabe bitten" in the "···" of a member on the members page: an account
  # admin asks an active member to hand over their conversations before they leave
  # (Actors::RequestConversationHandover, one row in the member's inbox).
  #
  # It reads no conversation, and the answer is the same for everybody it is
  # allowed for: the members list with one sentence, whether the member has
  # conversations or not, and also when the request of today exists already. A
  # refusal is the page's own (Pundit, as for the other writes of the members
  # page); a membership of another organisation is not found. Behind the switch
  # like the conversations themselves (ConversationsSwitch and the route
  # constraint).
  class ConversationHandoverRequestsController < BaseController
    include ConversationsSwitch

    def create
      membership = policy_scope(Membership).find(params[:membership_id])
      authorize membership, :request_handover?

      result = Actors::RequestConversationHandover.call(membership: membership, current_user: current_user)
      # The actor asks the same policy question again; its refusal is the page's.
      # Anything else that went wrong is no refusal: a 500, its text stays in the log.
      unless result.success?
        raise Pundit::NotAuthorizedError if result.code == :forbidden

        return head(:internal_server_error)
      end

      redirect_to organisation_memberships_path(current_organisation), status: :see_other,
                                                                       notice: t('member_management.handover_requested', name: membership.user.full_name)
    end
  end
end
