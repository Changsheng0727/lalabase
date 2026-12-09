# frozen_string_literal: true

# Whom an account admin may propose as a successor in the conversations of an
# organisation in which somebody is alone: its active members whose role takes
# a seat, the admin themselves included, never a guest
# (ConversationSuccessions.candidates_in, the one place of the rule). In
# the order of their names, for the select of the proposal page
# (Organisations::ConversationSuccessionsController), which looks a sent id up
# here again.
#
# Entry point: for
module Conversations
  class SuccessorCandidates
    # @return [ActiveRecord::Relation<User>]
    def self.for(organisation:)
      ConversationSuccessions.candidates_in(organisation.id).order(:first_name, :last_name, :id)
    end
  end
end
