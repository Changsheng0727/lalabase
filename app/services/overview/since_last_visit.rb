# frozen_string_literal: true

# What others did since the viewer last looked, per project and as counts, for the overview widget
# "Seit dem letzten Besuch" (Overview::SinceLastVisitComponent; plan of the overview, section 5.6).
# A state instead of a feed: one row per project that has something new, with how many
#
#   new_tickets   tickets created
#   done_tickets  tickets that are done now (by the project's OWN status values) and were set to
#                 that status since, outside a bulk run (Activity.feed)
#   comments      comments written
#   notes, documents, meetings   created
#
# by somebody else, from `since` on (Overview::LastVisit decides that moment).
#
# Every count is read through the rule of its own kind, in the projects handed in (the active
# projects the viewer may open):
#
# * tickets, notes, documents and meetings through their policy scope, which keeps a kind out of
#   a project where the viewer does not read that area;
# * ⚠️ comments through Post.readable_by, on tickets the viewer may read, never from activities:
#   a count that includes a private comment tells that it exists.
#
# One grouped query per kind, whatever the number of projects or rows.
#
# Entry point: rows
module Overview
  class SinceLastVisit
    KINDS = %w[new_tickets done_tickets comments notes documents meetings].freeze
    STATUS_CHANGED_KEY = 'ticket.status_changed'

    # One project with something new: `counts` holds the kinds above zero, in KINDS order.
    Row = Data.define(:project, :counts)

    def initialize(user:, organisation:, since:, projects:)
      @user = user
      @organisation = organisation
      @since = since
      @projects = projects.to_a
    end

    # The projects with something new, the busiest first, then by name.
    def rows
      @rows ||= projects.filter_map { |project| row_for(project) }
                        .sort_by { |row| [-row.counts.values.sum, row.project.name.to_s.downcase] }
    end

    private

    attr_reader :user, :organisation, :since, :projects

    def row_for(project)
      counts = KINDS.filter_map do |kind|
        count = counts_by_kind.fetch(kind)[project.id].to_i
        [kind, count] if count.positive?
      end
      Row.new(project: project, counts: counts.to_h) if counts.any?
    end

    # kind => { project_id => count }
    def counts_by_kind
      @counts_by_kind ||= KINDS.index_with { |kind| project_ids.empty? ? {} : send(:"count_#{kind}") }
    end

    def project_ids
      @project_ids ||= projects.map(&:id)
    end

    # One resolution of the ticket rule for the three counts that need it.
    def readable_tickets
      @readable_tickets ||= TicketPolicy::Scope.new(user, Ticket.where(project_id: project_ids)).resolve
    end

    def count_new_tickets
      by_others(readable_tickets, :creator_id).where(created_at: since..).group(:project_id).count
    end

    # Done now, and the ticket's LAST status change set the status it has now, since the cutoff,
    # by somebody else, outside a bulk run. "Done" is judged by each project's own values, like
    # "open" (Tickets::OpenWork): the same status name may mean done in one project and open in
    # another. A ticket closed and opened again since is not done, and is not counted; one the
    # viewer closed last is theirs, whoever closed it before.
    def count_done_tickets
      done = done_in_own_project
      return {} unless done

      closing = Activity.feed.where(id: last_status_change)
                        .where(created_at: since..).where.not(actor_id: user.id)
                        .where("LOWER(activities.parameters->>'to_status') = LOWER(tickets.custom_attributes->>'status')")
      readable_tickets.and(done).where(closing.arel.exists).group(:project_id).count
    end

    # The newest status change of the ticket of the outer row, bulk runs included: a bulk run
    # that closed the ticket last makes it not counted.
    def last_status_change
      Activity.where(organisation_id: organisation.id, trackable_type: 'Ticket', key: STATUS_CHANGED_KEY)
              .where('activities.trackable_id = tickets.id')
              .order(created_at: :desc, id: :desc).limit(1).select(:id)
    end

    # One term per set of done values, ORed (the shape of Tickets::OpenWork). A project without a
    # done value has no term: nothing there is done. nil when no project has one.
    def done_in_own_project
      closed = TicketAttributeDefinition.closed_status_values_by_project(project_ids)
      project_ids.group_by { |id| closed.fetch(id, []).sort }
                 .reject { |values, _ids| values.empty? }
                 .map { |values, ids| Ticket.where(project_id: ids).with_status_values(values) }
                 .reduce(:or)
    end

    def count_comments
      by_others(Post.readable_by(user, organisation).where(organisation_id: organisation.id), :user_id)
        .where(created_at: since..)
        .joins(:ticket).merge(readable_tickets)
        .group('tickets.project_id').count
    end

    def count_notes
      count_created(NotePolicy::Scope, Note)
    end

    def count_documents
      count_created(DocumentPolicy::Scope, Document)
    end

    def count_meetings
      count_created(MeetingPolicy::Scope, Meeting)
    end

    def count_created(scope_class, model)
      readable = scope_class.new(user, model.where(project_id: project_ids)).resolve
      by_others(readable, :creator_id).where(created_at: since..).group(:project_id).count
    end

    # Not the viewer's own. IS DISTINCT FROM keeps a row without an author (a comment of the
    # system; posts.user_id is the one author column that may be empty): a plain "<>" drops it
    # with the viewer's own.
    def by_others(relation, column)
      relation.where(relation.arel_table[column].is_distinct_from(user.id))
    end
  end
end
