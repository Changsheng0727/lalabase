# frozen_string_literal: true

# How a participant row names an entry of the people directory, for the two
# writers that resolve entries before Actors::SaveMeeting: the meeting form
# (Meetings::FormParticipants) and MCP/REST (Meetings::Intake). One key per
# participant (MeetingParticipant#one_key): a member is linked by user_id, the
# path the meeting form uses for members; a contact by person_id, which the
# actor takes from participant_links (normalized name => person id), never from
# a payload.
#
# Entry point: attach
module Meetings
  module DirectoryParticipant
    def self.attach(participant, entry, links)
      if entry.member?
        participant[:user_id] = entry.user.id
      else
        links[MeetingParticipant.normalize_name(participant[:display_name])] = entry.person.id
      end
    end
  end
end
