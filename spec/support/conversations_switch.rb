# frozen_string_literal: true

# Switches the conversations on for an example the way an instance does: the
# environment variable LALABASE_CONVERSATIONS, read by Conversations.enabled?
# at every call (the routes, the controllers and the navigation all ask it).
# Tag a group or an example with :conversations_on, or call
# switch_conversations(on:) to change it inside an example.
module ConversationsSwitchHelpers
  def switch_conversations(on:)
    environment = ENV.to_hash
    on ? environment[Conversations::ENV_FLAG] = Conversations::ENABLED_VALUE : environment.delete(Conversations::ENV_FLAG)
    stub_const('ENV', environment)
  end
end

RSpec.configure do |config|
  config.include ConversationsSwitchHelpers
  config.before(:each, :conversations_on) { switch_conversations(on: true) }
end
