# frozen_string_literal: true

# The things the viewer last worked on themselves, for the overview widget "Zuletzt bearbeitet"
# (Overview::MyRecentItemsComponent; plan of the overview, section 5.7): a jump list, newest
# first, each thing once. It holds something as soon as a person has worked once.
#
# "Worked on" is read where the application records who did something:
#
#   a ticket    any activity of the viewer on it outside a bulk run (Activity.feed): created,
#               edited, commented, assigned, a status set
#   a note      a version the viewer wrote (NoteVersion#author), or created by them
#   a document  a version the viewer uploaded (DocumentVersion#user), or created by them
#   a meeting   created or moved by the viewer. An edit of a meeting names nobody, so it does
#               not bring the meeting back up.
#
# A creation of a note, a document or a meeting is an activity on the PROJECT with the thing as
# its `secondary` (ProjectTrackable); none of the three is a trackable itself.
#
# Every thing is looked up again through the policy scope of its kind, in the projects handed in
# (the active projects the viewer may open): a ticket in a project the viewer has left since is
# not listed. Each source hands over its newest POOL_FACTOR x limit things, so things that are
# gone or no longer readable do not empty the list; a person whose newest things are nearly all
# unreadable gets a shorter list.
#
# Entry point: rows
module Overview
  class RecentItems
    POOL_FACTOR = 3
    SCOPES = {
      'Ticket' => [Ticket, TicketPolicy::Scope, [:project]],
      'Note' => [Note, NotePolicy::Scope, [:project]],
      'Document' => [Document, DocumentPolicy::Scope, %i[project current_version]],
      'Meeting' => [Meeting, MeetingPolicy::Scope, [:project]]
    }.freeze
    CREATED_TYPES = %w[Note Document Meeting].freeze

    # One thing and when the viewer last worked on it.
    Row = Data.define(:record, :at) do
      def kind
        record.class.name.underscore
      end
    end

    def initialize(user:, organisation:, project_ids:, limit:)
      @user = user
      @organisation = organisation
      @project_ids = project_ids
      @limit = limit
    end

    def rows
      @rows ||= begin
        candidates = project_ids.empty? ? [] : last_worked_on.sort_by { |_key, at| -at.to_f }.first(pool)
        records = readable_records(candidates.map(&:first))
        candidates.filter_map { |key, at| Row.new(record: records[key], at: at) if records.key?(key) }.first(limit)
      end
    end

    private

    attr_reader :user, :organisation, :project_ids, :limit

    def pool
      limit * POOL_FACTOR
    end

    # [type, id] => the last moment the viewer worked on it, over all four sources.
    def last_worked_on
      sources = [ticket_activities, created_things, note_versions, document_versions]
      sources.each_with_object({}) do |source, latest|
        source.each { |key, at| latest[key] = at if latest[key].nil? || at > latest[key] }
      end
    end

    def own_activities
      Activity.feed.for_actor(user).where(organisation_id: organisation.id)
    end

    def ticket_activities
      newest(own_activities.where(trackable_type: 'Ticket'), :trackable_id).transform_keys { |id| ['Ticket', id] }
    end

    def created_things
      newest(own_activities.where(trackable_type: 'Project', secondary_type: CREATED_TYPES), :secondary_type, :secondary_id)
    end

    def note_versions
      newest(NoteVersion.where(organisation_id: organisation.id, author_id: user.id), :note_id)
        .transform_keys { |id| ['Note', id] }
    end

    def document_versions
      newest(DocumentVersion.where(organisation_id: organisation.id, user_id: user.id), :document_id)
        .transform_keys { |id| ['Document', id] }
    end

    # The `pool` groups with the newest row, as { group => newest created_at }.
    def newest(relation, *columns)
      relation.group(*columns).order(relation.arel_table[:created_at].maximum.desc).limit(pool).maximum(:created_at)
    end

    # [type, id] => record, for the keys the viewer may still read, one query per kind.
    def readable_records(keys)
      keys.group_by(&:first).flat_map do |type, typed_keys|
        model, scope_class, preload = SCOPES.fetch(type)
        scope_class.new(user, model.where(id: typed_keys.map(&:last), project_id: project_ids)).resolve
                   .includes(*preload).map { |record| [[type, record.id], record] }
      end.to_h
    end
  end
end
