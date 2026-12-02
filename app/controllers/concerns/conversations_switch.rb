# frozen_string_literal: true

# Closes a controller of the conversations while they are switched off for the
# organisation in the address (Conversations.enabled_for_id?: LALABASE_CONVERSATIONS
# for every organisation, else the organisation's own switch): every action
# answers as if the address did not exist. The routes ask the same question
# (ConversationsSwitch.shut?), so a request normally ends there; this is the
# second door, for a route that is added without the constraint. Asked first,
# before the organisation is looked up, from the address: a deactivated member of
# an organisation that is off gets this 404, not the way to the organisation
# picker.
#
# Only somebody who belongs to the organisation (a membership row, active or not)
# hears that its doors are shut. Anybody else (nobody signed in, a member of
# other organisations) is answered by what follows, as on every page of an
# organisation they cannot open (the sign-in, the picker, a 404), the same
# whether conversations are on there or off: the answer of a closed door would
# tell a stranger the switch of an organisation that is not theirs.
#
# Only the doors hang on the switch. Who reads a conversation is a rule of the
# data and is asked the same way with the switch on or off.
module ConversationsSwitch
  extend ActiveSupport::Concern

  # Whether the doors of the conversations are shut for this person at the address
  # of this organisation. Asks the database nothing while the instance switch is on.
  def self.shut?(organisation_id, user)
    return false if Conversations.enabled_for_id?(organisation_id)
    return false if user.nil?

    id = Lalabase::Uuid.dashed(organisation_id.to_s)
    id.present? && Membership.exists?(user_id: user.id, organisation_id: id)
  end

  included do
    prepend_before_action :require_conversations
  end

  private

  def require_conversations
    raise ActionController::RoutingError, 'Not Found' if ConversationsSwitch.shut?(params[:organisation_id], current_user)
  end
end
