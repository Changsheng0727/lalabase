# frozen_string_literal: true

# The participant field of the meeting form: the options it offers and what a
# posted selection is. Three kinds of option, in this order:
# * member: everyone who may read the project's meetings, active members only,
#   value "user:<id>";
# * contact: the contacts of the writer's own people directory
#   (People::Directory, nothing without the people right), value
#   "person:<id>", with the line the people list shows under the name
#   (People::Directory::Entry#detail);
# * external: free names of the meetings the writer may read and of this
#   meeting, value the name itself.
#
# A contact picked in the field is saved linked. The form posts its id; #links
# resolves it through the same directory and hands the link to
# Actors::SaveMeeting as participant_links (an actor takes no person_id from a
# payload). An id the writer may not see is dropped: the row is saved as the
# plain name it came with, the rule SaveMeeting applies to a foreign user_id.
# One save links a contact to one row, as the link dialog does
# (Actors::LinkMeetingParticipant#link_contact), and only a row without a link:
# SaveMeeting never replaces one, so a row linked to what the writer cannot see
# (shown as its plain name) keeps its link when a contact of that name is
# picked in its place.
#
# Entry point: options
module Meetings
  class FormParticipants
    def initialize(viewer:, organisation:, project:)
      @viewer = viewer
      @organisation = organisation
      @project = project
    end

    # Ordered options for the <select multiple> of the form, each
    # { value:, label:, type: (:member|:person|:external), detail:, selected: }.
    # A participant linked to a contact the writer sees is that contact,
    # selected, under the name the meeting gave it (the posted name finds its
    # row again). A contact has one option, so a second participant linked to
    # it (Meetings::Intake can write two) stands as its plain name: posted
    # back, it finds its row by that name and keeps its link. Left out of the
    # options, it would be deleted by the next save. Every other participant
    # without an account is its plain name, so a writer without the people
    # right saves it as a name and the row keeps its link (SaveMeeting matches
    # rows by name). A name is offered once. A suggestion that bears the name
    # of a contact option is left out, never a participant of this meeting. A
    # suggestion that bears the name of a participant is that participant's
    # option, in the newest spelling of the suggestions (as before contacts were
    # offered), and a save writes that spelling to the row.
    def options(meeting)
      participants = meeting.meeting_participants.to_a
      linked = participants.select { |p| p.user_id.nil? && contacts.key?(p.person_id) }.uniq(&:person_id)
      named = participants - linked - participants.select(&:user_id)
      offered_contacts = contact_options(linked)

      member_options(participants) + offered_contacts + external_options(named, offered_contacts)
    end

    # Takes person_id out of every posted row and returns the links for
    # SaveMeeting (normalized name => person id). A row whose id names a contact
    # the writer sees is linked, the first row of a contact only; one that names
    # the row of an active member the writer sees becomes that member; anything
    # else stays the plain name.
    def links(rows)
      result = {}
      rows.each do |row|
        entry = picked_entry(row.delete(:person_id))
        next if entry.nil? || row[:user_id].present?
        next if !entry.member? && result.value?(entry.person.id)

        DirectoryParticipant.attach(row, entry, result)
      end
      result
    end

    private

    def picked_entry(person_id)
      directory.person_entry(person_id) if person_id.is_a?(String) && person_id.present?
    end

    def directory
      @directory ||= People::Directory.new(viewer: @viewer, organisation: @organisation)
    end

    # The contact entries of the writer's directory by person id, in its order.
    def contacts
      @contacts ||= directory.all_entries.reject(&:member?).index_by { |entry| entry.person.id }
    end

    def member_options(participants)
      selected_user_ids = participants.filter_map(&:user_id).to_set
      options = member_suggestions.map do |s|
        option("user:#{s[:user_id]}", s[:display_name], :member, selected: selected_user_ids.include?(s[:user_id]))
      end
      seen = member_suggestions.to_set { |s| s[:user_id] }
      # A linked member who no longer reads the project's meetings stays
      # selected, so a save keeps the link instead of dropping the option.
      participants.each do |p|
        next if p.user_id.blank? || seen.include?(p.user_id)

        seen << p.user_id
        options << option("user:#{p.user_id}", p.display_name, :member, selected: true)
      end
      options
    end

    def contact_options(linked)
      linked_names = linked.to_h { |p| [p.person_id, p.display_name] }
      contacts.values.map do |entry|
        id = entry.person.id
        option("person:#{id}", linked_names.fetch(id, entry.person.name), :person,
               detail: entry.detail, selected: linked_names.key?(id))
      end
    end

    def external_options(named, offered_contacts)
      own = named.to_set(&:normalized_name)
      seen = offered_contacts.to_set { |o| MeetingParticipant.normalize_name(o[:label]) } - own
      (external_suggestions + named.map(&:display_name)).filter_map do |name|
        norm = MeetingParticipant.normalize_name(name)
        next if seen.include?(norm)

        seen << norm
        option(name, name, :external, selected: own.include?(norm))
      end
    end

    def option(value, label, type, selected:, detail: nil)
      { value: value, label: label, type: type, detail: detail, selected: selected }
    end

    # Everyone who may READ this project's meetings, whether or not already a
    # participant. Canonical source = Project#users_with_access(:read, :meetings):
    # org admins, global-role users AND direct ProjectPermissions, filtered to
    # active members, exactly like the ticket-assignee picker
    # (TicketsHelper#assignable_users_for). NOT @project.permitted_users: that is
    # ONLY direct ProjectPermission rows, so members with access via org-admin / a
    # global role (including the org owner) were never suggested.
    def member_suggestions
      @member_suggestions ||=
        User.where(id: @project.users_with_access(:read, :meetings)
                               .where(id: @organisation.active_users.select(:id))
                               .ids)
            .order(:last_name, :first_name)
            .map { |u| { display_name: u.display_name, user_id: u.id } }
    end

    # Free names of earlier meetings the writer may read, newest spelling first,
    # so the first row seen per normalized name wins.
    def external_suggestions
      project_ids = AccessCheck::ProjectAccessService.accessible_project_ids(
        @viewer, @organisation, action: :read, area: :meetings
      )
      return [] if project_ids.blank?

      rows = MeetingParticipant.joins(:meeting)
                               .where(meetings: { project_id: project_ids }, user_id: nil)
                               .order(created_at: :desc)
                               .pluck(:normalized_name, :display_name)
      rows.uniq(&:first).map(&:last)
    end
  end
end
