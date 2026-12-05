# frozen_string_literal: true

# The lane of a page above the organisations: what the two pages that hold a lane of an
# organisation there share (the inbox, AllInboxesController, and the conversations,
# AllConversationsController). Such a page runs without a tenant and has no
# organisation; its lane shows something of ONE organisation, so the request that
# draws the lane takes that organisation for its own, for as long as it draws.
#
# It includes InboxLane and answers one of its questions another way: above the
# organisations the lane parameters of the conversations are asked of the person, not
# of an organisation.
module LaneAboveOrganisations
  extend ActiveSupport::Concern
  include InboxLane

  private

  # Above the organisations the two lane parameters of the conversations
  # (?conversation=, ?new=conversation) are asked of the person: they name something
  # while one of their active organisations has conversations
  # (Conversations.enabled_for?). What they name stands in an organisation that is on: a
  # conversation found by Conversations::Locate only there
  # (#conversation_lane_organisation), the form only for Conversations.organisations_for,
  # and a row's lane asks the row's organisation. Asked once per request.
  def lane_conversations_on?
    return @lane_conversations_on if defined?(@lane_conversations_on)

    @lane_conversations_on = Conversations.enabled_for?(current_user)
  end

  # The organisation in which the person reads the conversation ?conversation= names, if
  # conversations are on there (the instance switch or its own): a conversation of an
  # organisation switched off names nothing, like any other refusal. Found through the
  # read rule, per organisation under its own tenant (Conversations::Locate).
  def conversation_lane_organisation
    organisation = Conversations::Locate.call(user: current_user, id: params[:conversation])
    organisation if organisation && Conversations.enabled_in?(organisation)
  end

  # The organisation of the lane as the current one of this request, for its
  # tenant, the policies (they decide by the tenant of the thread) and the three
  # readers in the partials of an organisation (@current_organisation,
  # current_organisation, Current.organisation). Set before anything builds the view
  # context, and put back afterwards, also when the lane raises. The session keeps
  # its organisation.
  def in_lane_organisation(organisation)
    saved = [@current_organisation, @current_membership, Current.organisation]
    ActsAsTenant.with_tenant(organisation) do
      @current_organisation = organisation
      @current_membership = current_user.active_memberships.find_by(organisation: organisation)
      Current.organisation = organisation
      yield
    end
  ensure
    @current_organisation, @current_membership, Current.organisation = saved
  end
end
