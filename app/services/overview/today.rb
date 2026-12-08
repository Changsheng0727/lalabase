# frozen_string_literal: true

# What needs the viewer today, in one organisation, for the overview widget "Heute"
# (Overview::TodayComponent; plan of the overview, slice 2, section 5.2). One list in groups,
# in this order, each ticket in exactly one group:
#
#   overdue        my open tickets due before today
#   due_today      my open tickets due today
#   due_this_week  my open tickets due later this week
#   high_priority  my open tickets of high priority that no group above holds
#   unread         unread mentions of me, and unread conversation rows where conversations are
#                  off (where they are on, Inbox::ListedElsewhere lists them under "Nachrichten")
#   meetings       meetings of the last MEETING_DAYS days with open ticket suggestions, that I
#                  created or am a linked participant of, in a project where I may write meetings
#                  (the rule of MeetingPolicy#update?, asked once for the projects): one row per
#                  meeting with the number of its open suggestions
#   todos          my open to-dos of the notepad (PersonalTask, mine alone, never an admin's view)
#   other_open     open tickets of the organisation that are not mine, only while the groups
#                  above hold fewer than OTHER_OPEN_BELOW rows
#
# "Open, readable, mine" is Tickets::OpenWork's, never written out here. A row about a
# conversation is named by its event, never by the conversation (root CLAUDE.md), and this file
# names none of the three conversation models. A ticket that waits (Tickets::Waiting) sorts to
# the end of its group: it is mine, and I cannot work on it now.
#
# Every read is memoised, and Dashboard::DailyBriefing#today hands one instance per request to
# both the widget and the sentence above the rows (Overview::FocusSentenceComponent), so they
# share one set of queries and cannot tell two numbers. The widget's limit cuts its rows
# (#groups), never the instance: the counts the sentence reads do not depend on it.
#
# Entry point: groups, overdue_count, unread_count, assigned_open_count
module Overview
  class Today
    TICKET_GROUP_KEYS = %w[overdue due_today due_this_week high_priority].freeze
    GROUP_KEYS = (TICKET_GROUP_KEYS + %w[unread meetings todos other_open]).freeze
    # Without the days a suggestion nobody wants would stand here for ever.
    MEETING_DAYS = 14
    UNREAD_EVENT_TYPES = [
      Notifications::Constants::EVENT_TYPE_MENTION,
      Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED
    ].freeze
    # The organisation's other open tickets fill a quiet list, never a busy one.
    OTHER_OPEN_BELOW = 5

    # One group: its key, the rows the limit left, and how many it holds in all.
    Group = Data.define(:key, :rows, :total)
    # A row of the meetings group: the meeting and the number of its open suggestions.
    MeetingRow = Data.define(:meeting, :open_suggestions)
    # What a row of the meetings group shows (its title, its project, the link): a meeting's
    # transcript and notes are long, and none of them is drawn.
    MEETING_ROW_COLUMNS = %i[id title project_id occurred_at].freeze

    def initialize(organisation:, user:)
      @organisation = organisation
      @user = user
    end

    # The groups that hold a row, in GROUP_KEYS order, each cut to `limit` rows.
    def groups(limit:)
      @groups ||= {}
      @groups[limit] ||= begin
        mine = ticket_groups(limit) + [unread_group(limit), meetings_group(limit), todos_group(limit)].compact
        mine + [other_open_group(mine, limit)].compact
      end
    end

    # Every ticket shown, for the waiting marks of the rows (one count for all of them).
    def tickets(limit:)
      groups(limit: limit).select { |group| ticket_group?(group.key) }.flat_map(&:rows)
    end

    def ticket_group?(key)
      TICKET_GROUP_KEYS.include?(key) || key == 'other_open'
    end

    # My overdue open tickets, all of them (the group's total, not the rows the limit left).
    def overdue_count
      claimed_tickets.fetch('overdue').size
    end

    # The rows of the unread group, all of them.
    def unread_count
      @unread_count ||= unread_rows.count
    end

    # Every open ticket assigned to me, whatever group holds it or none.
    def assigned_open_count
      @assigned_open_count ||= open_work.assigned.count
    end

    private

    attr_reader :organisation, :user

    def open_work
      @open_work ||= Tickets::OpenWork.new(user: user, organisation: organisation)
    end

    # Each of my open tickets lands in the first group that matches it. My open tickets are a
    # bounded set, so the groups are read whole and cut after claiming, and a group's total is
    # what it claimed.
    def ticket_groups(limit)
      waiting = waiting_ids(claimed_tickets.values.flatten.map(&:id))
      claimed_tickets.filter_map do |key, tickets|
        next if tickets.empty?

        # A stable partition: waiting tickets keep their order among themselves, at the end.
        ordered = tickets.partition { |ticket| !waiting.include?(ticket.id) }.flatten
        Group.new(key: key, rows: ordered.first(limit), total: tickets.size)
      end
    end

    # key => the tickets that group claimed, in TICKET_GROUP_KEYS order.
    def claimed_tickets
      @claimed_tickets ||= begin
        seen = Set.new
        TICKET_GROUP_KEYS.index_with do |key|
          read_today_group(key, &:to_a).select { |ticket| seen.add?(ticket.id) }
        end
      end
    end

    def unread_group(limit)
      total = unread_count
      return if total.zero?

      Group.new(key: 'unread', rows: unread_rows.recent.includes(:actor, :project).limit(limit).to_a, total: total)
    end

    # The rows are read by the ids the counts found, not through the join again: a meeting that
    # gains its first open suggestion between the two statements is in neither.
    def meetings_group(limit)
      counts = open_suggestion_counts
      return if counts.empty?

      meetings = Meeting.where(id: counts.keys).select(*MEETING_ROW_COLUMNS).includes(:project)
                        .order(occurred_at: :desc).limit(limit).to_a
      rows = meetings.map { |meeting| MeetingRow.new(meeting: meeting, open_suggestions: counts.fetch(meeting.id)) }
      Group.new(key: 'meetings', rows: rows, total: counts.size)
    end

    # meeting id => its open suggestions, for the meetings of the group.
    def open_suggestion_counts
      @open_suggestion_counts ||= meetings_with_open_suggestions.group(:id).count
    end

    def todos_group(limit)
      todos = PersonalTask.where(user: user).open
      total = todos.count
      return if total.zero?

      Group.new(key: 'todos', rows: todos.ordered.limit(limit).to_a, total: total)
    end

    # Meetings joined to their open suggestions: a meeting stands once per open suggestion, so
    # the caller groups it. Mine (creator or linked participant), recent, and in a
    # project where I may write meetings among the active projects I may open.
    def meetings_with_open_suggestions
      @meetings_with_open_suggestions ||= begin
        project_ids = open_work.project_ids &
                      AccessCheck::ProjectAccessService.accessible_project_ids(user, organisation, action: :write,
                                                                                                   area: :meetings)
        mine = Meeting.where(creator_id: user.id)
                      .or(Meeting.where(id: MeetingParticipant.where(user_id: user.id).select(:meeting_id)))
        Meeting.joins(:meeting_ticket_suggestions)
               .merge(MeetingTicketSuggestion.open)
               .where(project_id: project_ids, occurred_at: MEETING_DAYS.days.ago..)
               .where(id: mine.select(:id))
      end
    end

    def other_open_group(mine, limit)
      return unless mine.sum { |group| group.rows.size } < OTHER_OPEN_BELOW

      others = open_work.open.where.not(id: Ticket.assigned_to(user).select(:id))
      rows = others.includes(:project).order(updated_at: :desc).limit(limit).to_a
      return if rows.empty?

      Group.new(key: 'other_open', rows: rows, total: others.count)
    end

    # Every read of a ticket group runs inside this frame: two due groups differ in nothing but
    # their dates, which the detector of repeated queries takes for a loop over records. Named
    # for its allow list (spec/support/prosopite.rb), like the bucket frame of "my open tickets".
    def read_today_group(key)
      yield ticket_scope(key)
    end

    def ticket_scope(key)
      mine = open_work.assigned.includes(:project)
      case key
      when 'high_priority' then mine.high_priority.order(updated_at: :desc)
      else mine.matching_due_preset(key, already_open: true).order_by_due_date
      end
    end

    # The ids among `ticket_ids` that wait on an open ticket, in one count for all groups.
    def waiting_ids(ticket_ids)
      Tickets::Waiting.counts_for(ticket_ids).select { |_id, counts| counts[:waiting_on].positive? }.keys.to_set
    end

    def unread_rows
      @unread_rows ||= Inbox::ListedElsewhere.without(
        user.notifications.channel_in_app.unread.where(organisation: organisation, event_type: UNREAD_EVENT_TYPES)
            .accessible_for(user, organisation),
        organisation_ids: Inbox::ListedElsewhere.organisation_ids(organisations: [organisation])
      )
    end
  end
end
