# frozen_string_literal: true

# The switch for conversations (messages between members of one organisation),
# and the namespace for what serves them.
# Entry point: enabled?
#
# Off unless LALABASE_CONVERSATIONS=1 is set in the environment of the
# instance. Asked when something runs, not at boot, and on for the value 1
# only (the rule of Lalabase::Demo): a blanked line or a line meant as "off"
# must not switch it on.
#
# What asks it are the doors: the routes of the conversations (a constraint
# in config/routes.rb), their controllers once more (ConversationsSwitch), the
# rows of the navigation, the way from a notification to its conversation
# (Organisations::NotificationsController#open), and the live signal of a
# conversation (Conversations::LiveSignal) and its channel
# (Conversations::LiveChannel). Switched off, each of them
# answers as if conversations did not exist. The models, the policy, the
# writers, Notification.readable and the personal data export do not ask it
# and never will: who reads a conversation is a rule of the data
# (Conversation.visible_to), and a rule of the data does not hang on the
# environment.
#
# The switch is for the whole instance. It does not know organisations.
module Conversations
  ENV_FLAG = 'LALABASE_CONVERSATIONS'
  # The only value that switches it on.
  ENABLED_VALUE = '1'

  def self.enabled?(env = ENV)
    env[ENV_FLAG].to_s.strip == ENABLED_VALUE
  end

  # The organisations a person may write in above them (the inbox at /inbox: "In" of the
  # form, "+ Nachricht", Conversations::Locate): their active organisations, by name. The
  # one place a later switch per organisation narrows. Who may write to whom inside one is
  # Conversations::Recipients and ConversationPolicy.
  def self.organisations_for(user)
    return Organisation.none if user.nil?

    user.active_organisations.order(:name, :id)
  end
end
