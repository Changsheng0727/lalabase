# frozen_string_literal: true

module Organisations
  # "Um Übergabe bitten" in the "···" of a member on the members page: an account
  # admin asks an active member to hand over their conversations before they leave
  # (Actors::RequestConversationHandover, one row in the member's inbox).
  #
  # It reads no conversation, and the answer is the same for everybody it is
  # allowed for: the members list as it stood, with one sentence, whether the member has
  # conversations or not, and also when the request of today exists already. A
  # refusal is the page's own (Pundit, as for the other writes of the members
  # page); a membership of another organisation is not found. Behind the switch
  # like the conversations themselves (ConversationsSwitch and the route
  # constraint).
  class ConversationHandoverRequestsController < BaseController
    include ConversationsSwitch

    # What the members list keeps in its address (Organisations::MembershipsHelper#membership_list_params).
    LIST_STATE = %w[q sort direction membership_id].freeze

    def create
      membership = policy_scope(Membership).find(params[:membership_id])
      authorize membership, :request_handover?

      result = Actors::RequestConversationHandover.call(membership: membership, current_user: current_user)
      # The actor asks the same policy question again, under a lock of the member's
      # row; its refusal is the page's.
      # Anything else that went wrong is no refusal: a 500, its text stays in the log.
      unless result.success?
        raise Pundit::NotAuthorizedError if result.code == :forbidden

        return head(:internal_server_error)
      end

      notice = t('member_management.handover_requested', name: helpers.viewer_display_name(membership.user))
      redirect_to organisation_memberships_path(current_organisation, **list_state), status: :see_other, notice: notice
    end

    private

    # The members list as it stood (the entry carries it in its form,
    # membership_list_params): its search, its order and an open panel, as after a
    # change of a member. Read from the body: in `params` the path's :membership_id,
    # the member asked, hides the open panel's. Text values only.
    def list_state
      request.request_parameters.slice(*LIST_STATE).select { |_key, value| value.is_a?(String) }.symbolize_keys
    end
  end
end
